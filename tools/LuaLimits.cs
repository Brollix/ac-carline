// LuaJIT limits that MoonSharp doesn't enforce, so the offline check catches them before the game does:
// at most 200 local variables alive at once in a function (LUAI_MAXVARS) and 60 upvalues per function
// (LJ_MAX_UPVAL). CSP refuses to load the whole script if any function goes over.
// A small scanner, not a full parser: enough for the code style of this project. C# 5 (Windows' csc).

using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

class LuaLimits {
    // LuaJIT's own limits are 200 locals and 60 upvalues. The check is stricter: a file over `maxLocals` (150 by default,
    // decided on 2026-11-05) fails, so no module gets close to the wall again.
    public const int HardLocals = 200, DefaultMaxLocals = 150;
    const int MaxUpvalues = 60;
    int _maxLocals = DefaultMaxLocals;

    class Block {
        public int Fn;
        public readonly List<string> Names = new List<string>();
    }

    class Fn {
        public int Line, Parent, MaxActive;
        public readonly HashSet<string> Upvalues = new HashSet<string>();
    }

    struct Tok {
        public string Text;
        public int Line;
    }

    static readonly HashSet<string> Keywords = new HashSet<string> {
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local",
        "nil", "not", "or", "repeat", "return", "then", "true", "until", "while"
    };

    static readonly HashSet<string> StatementStart = new HashSet<string> {
        "if", "for", "while", "do", "return", "local", "end", "until", "repeat", "break", "else", "elseif", "goto"
    };

    readonly List<Fn> _fns = new List<Fn>();
    readonly List<Block> _blocks = new List<Block>();
    List<Tok> _toks;

    // Removes comments and string contents, keeping line breaks so line numbers stay right
    static string Strip(string s) {
        var sb = new StringBuilder(s.Length);
        var i = 0;
        while (i < s.Length) {
            var c = s[i];
            if (c == '-' && i + 1 < s.Length && s[i + 1] == '-') {
                var m = Regex.Match(s.Substring(i + 2, Math.Min(10, s.Length - i - 2)), @"^\[(=*)\[");
                int end;
                if (m.Success) {
                    var close = "]" + m.Groups[1].Value + "]";
                    end = s.IndexOf(close, i, StringComparison.Ordinal);
                    end = end < 0 ? s.Length : end + close.Length;
                } else {
                    end = s.IndexOf('\n', i);
                    if (end < 0) end = s.Length;
                }
                for (var k = i; k < end; k++) if (s[k] == '\n') sb.Append('\n');
                i = end;
            } else if (c == '"' || c == '\'') {
                sb.Append("\"\"");
                i++;
                while (i < s.Length && s[i] != c) {
                    if (s[i] == '\\') i++;
                    else if (s[i] == '\n') sb.Append('\n');
                    i++;
                }
                i++;
            } else if (c == '[' && i + 1 < s.Length && (s[i + 1] == '[' || s[i + 1] == '=')) {
                var m = Regex.Match(s.Substring(i, Math.Min(10, s.Length - i)), @"^\[(=*)\[");
                if (!m.Success) {
                    sb.Append(c);
                    i++;
                    continue;
                }
                var close = "]" + m.Groups[1].Value + "]";
                var end = s.IndexOf(close, i, StringComparison.Ordinal);
                end = end < 0 ? s.Length : end + close.Length;
                sb.Append("\"\"");
                for (var k = i; k < end; k++) if (s[k] == '\n') sb.Append('\n');
                i = end;
            } else {
                sb.Append(c);
                i++;
            }
        }
        return sb.ToString();
    }

    static List<Tok> Tokens(string s) {
        var list = new List<Tok>();
        var line = 1;
        foreach (Match m in Regex.Matches(s, @"\n|[A-Za-z_][A-Za-z_0-9]*|\d[\d.xXa-fA-F]*|\.\.\.?|[^\s]")) {
            if (m.Value == "\n") {
                line++;
                continue;
            }
            list.Add(new Tok { Text = m.Value, Line = line });
        }
        return list;
    }

    static bool IsName(string t) {
        return t.Length > 0 && (char.IsLetter(t[0]) || t[0] == '_') && !Keywords.Contains(t);
    }

    string T(int i) { return i >= 0 && i < _toks.Count ? _toks[i].Text : ""; }
    Block Top { get { return _blocks[_blocks.Count - 1]; } }

    int Active(int fn) {
        var n = 0;
        foreach (var b in _blocks) if (b.Fn == fn) n += b.Names.Count;
        return n;
    }

    void Declare(IEnumerable<string> names) {
        Top.Names.AddRange(names);
        var a = Active(Top.Fn);
        if (a > _fns[Top.Fn].MaxActive) _fns[Top.Fn].MaxActive = a;
    }

    void Use(string name) {
        var fn = Top.Fn;
        for (var i = _blocks.Count - 1; i >= 0; i--) {
            if (!_blocks[i].Names.Contains(name)) continue;
            // found in an enclosing function: an upvalue of every function in between
            for (var f = fn; f >= 0 && f != _blocks[i].Fn; f = _fns[f].Parent) _fns[f].Upvalues.Add(name);
            return;
        }
    }

    // 'function' at i: skips the name (a.b:c), reads parameters, opens the function block; returns the index of ')'
    int OpenFunction(int i) {
        var j = i + 1;
        var isMethod = false;
        while (j < _toks.Count && T(j) != "(") {
            if (T(j) == ":") isMethod = true;
            if (j == i + 1 && IsName(T(j))) Use(T(j));
            j++;
        }
        var parameters = new List<string>();
        if (isMethod) parameters.Add("self");
        for (j++; j < _toks.Count && T(j) != ")"; j++) {
            if (IsName(T(j))) parameters.Add(T(j));
        }
        _fns.Add(new Fn { Line = _toks[i].Line, Parent = Top.Fn });
        _blocks.Add(new Block { Fn = _fns.Count - 1 });
        Declare(parameters);
        return j;
    }

    List<string> Run(string source) {
        _toks = Tokens(Strip(source));
        _fns.Add(new Fn { Line = 1, Parent = -1 });
        _blocks.Add(new Block { Fn = 0 });
        List<string> loopVars = null;     // for-loop variables, declared in the next 'do' block

        for (var i = 0; i < _toks.Count; i++) {
            var t = T(i);
            var prev = T(i - 1);
            if (t == "local" && T(i + 1) == "function") {
                Declare(new[] { T(i + 2) });     // local function f: f is visible inside itself
                i = OpenFunction(i + 1);
            } else if (t == "local") {
                var names = new List<string>();
                var j = i + 1;
                while (j < _toks.Count && IsName(T(j))) {
                    names.Add(T(j));
                    j++;
                    if (T(j) == ",") j++;
                    else break;
                }
                // the values are evaluated before the names exist: they're handled by the main loop,
                // and the names are declared once the statement ends (the next token on a later line
                // that can't continue an expression), or right away if there's no '='
                if (T(j) != "=") {
                    Declare(names);
                    i = j - 1;
                } else {
                    var depth = 0;
                    var k = j + 1;
                    for (; k < _toks.Count; k++) {
                        var x = T(k);
                        if (x == "function") break;      // a function value: names come after it, close enough
                        if (depth == 0 && StatementStart.Contains(x)) break;   // next statement on the same line
                        if (x == "(" || x == "{" || x == "[") depth++;
                        else if (x == ")" || x == "}" || x == "]") depth--;
                        if (IsName(x) && T(k - 1) != "." && T(k - 1) != ":") Use(x);
                        var next = T(k + 1);
                        if (depth == 0 && k + 1 < _toks.Count && _toks[k + 1].Line != _toks[k].Line &&
                            x != "," && x != ".." && x != "=" && x != "and" && x != "or" && next != "," && next != ".." &&
                            next != "or" && next != "and" && next != "(") break;
                    }
                    Declare(names);
                    i = IsFunctionAt(k) || StatementStart.Contains(T(k)) ? k - 1 : k;
                }
            } else if (t == "function") {
                i = OpenFunction(i);
            } else if (t == "for") {
                loopVars = new List<string>();
                var j = i + 1;
                while (j < _toks.Count && T(j) != "=" && T(j) != "in") {
                    if (IsName(T(j))) loopVars.Add(T(j));
                    j++;
                }
                i = j;
            } else if (t == "do" || t == "if" || t == "repeat") {
                _blocks.Add(new Block { Fn = Top.Fn });
                if (t == "do" && loopVars != null) {
                    Declare(loopVars);
                    loopVars = null;
                }
            } else if (t == "end" || t == "until") {
                if (_blocks.Count > 1) _blocks.RemoveAt(_blocks.Count - 1);
            } else if (IsName(t) && prev != "." && prev != ":" && prev != "goto") {
                Use(t);
            }
        }

        var problems = new List<string>();
        for (var f = 0; f < _fns.Count; f++) {
            var where = f == 0 ? "main chunk" : "function at line " + _fns[f].Line;
            if (_fns[f].MaxActive > _maxLocals) {
                problems.Add(string.Format("{0} has {1} local variables alive at once (the check allows {2}; LuaJIT {3})", where, _fns[f].MaxActive, _maxLocals, HardLocals));
            }
            if (_fns[f].Upvalues.Count > MaxUpvalues) {
                problems.Add(string.Format("{0} uses {1} upvalues (LuaJIT allows {2}): {3}", where, _fns[f].Upvalues.Count, MaxUpvalues, string.Join(" ", _fns[f].Upvalues)));
            }
        }
        return problems;
    }

    bool IsFunctionAt(int k) { return T(k) == "function"; }

    public static List<string> Check(string source) {
        return Check(source, DefaultMaxLocals);
    }

    public static List<string> Check(string source, int maxLocals) {
        return new LuaLimits { _maxLocals = maxLocals }.Run(source);
    }
}
