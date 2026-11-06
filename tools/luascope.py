#!/usr/bin/env python3
"""Scope-aware reader for Lua source, used to move code between modules without breaking names.

A small recursive-descent parser (Lua 5.1 / LuaJIT syntax, enough for this project) that resolves every
variable reference to the declaration it uses. It does not run or compile anything.

Library use (see tools/modularize.py):
    src = Source(text)            # parses; src.refs = every reference, src.decls = every declaration
    ref.tok  -> token index, ref.decl -> Decl or None (a global), ref.fn -> top-level function chain

Command line:
    python tools/luascope.py app/CarLine/CarLine.lua            # file-level names: where they live and who uses them
    python tools/luascope.py app/CarLine/CarLine.lua --globals  # global reads/writes (names nothing declares)
"""
import re
import sys

KEYWORDS = {
    'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function', 'goto', 'if', 'in', 'local',
    'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until', 'while',
}


class Tok:
    __slots__ = ('kind', 'text', 'start', 'end', 'line')

    def __init__(self, kind, text, start, end, line):
        self.kind, self.text, self.start, self.end, self.line = kind, text, start, end, line

    def __repr__(self):
        return 'Tok(%s %r line %d)' % (self.kind, self.text, self.line)


def tokenize(s):
    toks = []
    i, n, line = 0, len(s), 1
    while i < n:
        c = s[i]
        if c == '\n':
            line += 1
            i += 1
        elif c in ' \t\r':
            i += 1
        elif s.startswith('--', i):
            m = re.match(r'--\[(=*)\[', s[i:i + 40])
            if m:
                close = ']' + m.group(1) + ']'
                j = s.find(close, i)
                j = n if j < 0 else j + len(close)
                line += s.count('\n', i, j)
                i = j
            else:
                j = s.find('\n', i)
                i = n if j < 0 else j
        elif c in '"\'':
            j = i + 1
            while j < n and s[j] != c:
                if s[j] == '\\':
                    j += 1
                j += 1
            j += 1
            toks.append(Tok('str', s[i:j], i, j, line))
            line += s.count('\n', i, j)
            i = j
        elif c == '[' and re.match(r'\[=*\[', s[i:i + 40]):
            m = re.match(r'\[(=*)\[', s[i:i + 40])
            close = ']' + m.group(1) + ']'
            j = s.find(close, i)
            j = n if j < 0 else j + len(close)
            toks.append(Tok('str', s[i:j], i, j, line))
            line += s.count('\n', i, j)
            i = j
        elif c.isalpha() or c == '_':
            m = re.compile(r'[A-Za-z_][A-Za-z_0-9]*').match(s, i)
            t = m.group(0)
            toks.append(Tok('kw' if t in KEYWORDS else 'name', t, i, m.end(), line))
            i = m.end()
        elif c.isdigit() or (c == '.' and i + 1 < n and s[i + 1].isdigit()):
            m = re.compile(r'0[xX][0-9a-fA-F]+|\d*\.?\d+(?:[eE][+-]?\d+)?').match(s, i)
            toks.append(Tok('num', m.group(0), i, m.end(), line))
            i = m.end()
        else:
            for op in ('...', '..', '==', '~=', '<=', '>=', '::'):
                if s.startswith(op, i):
                    toks.append(Tok('op', op, i, i + len(op), line))
                    i += len(op)
                    break
            else:
                toks.append(Tok('op', c, i, i + 1, line))
                i += 1
    toks.append(Tok('eof', '<eof>', n, n, line))
    return toks


class Decl:
    def __init__(self, name, tok, scope, fn, kind):
        self.name, self.tok, self.scope, self.fn, self.kind = name, tok, scope, fn, kind
        self.refs = []        # Ref objects that resolve here
        self.top = False      # declared in the main chunk's own block (a "file-level" local)
        self.alive = 0        # locals alive in its function when it was declared


class Ref:
    def __init__(self, tok, decl, fn, write):
        self.tok, self.decl, self.fn, self.write = tok, decl, fn, write
        self.fwrite = False   # x[i] = ... or x.f = ... : the table is filled here, the name is not reassigned


class Scope:
    def __init__(self, parent, fn):
        self.parent, self.fn, self.names = parent, fn, {}
        self.count = 0        # locals declared in this scope so far (a name declared twice counts twice, like LuaJIT)


class Fn:
    """A function body. chain = enclosing functions, outermost first (the main chunk is chain[0])."""
    def __init__(self, parent, name, line):
        self.parent, self.name, self.line = parent, name, line
        self.top = None       # the function directly under the main chunk that contains this one (self if it is one)


class ParseError(Exception):
    pass


class Source:
    def __init__(self, text):
        self.text = text
        self.toks = tokenize(text)
        self.p = 0
        self.refs, self.decls, self.fns = [], [], []
        self.main = Fn(None, '<main>', 1)
        self.main.top = None
        self.fns.append(self.main)
        self.scope = Scope(None, self.main)
        self.fn = self.main
        self.main_scope = self.scope
        self.block(until=('eof',))
        # every reference sits somewhere: nothing left to do

    # -- token helpers ------------------------------------------------------------------------------------
    @property
    def t(self):
        return self.toks[self.p]

    def peek(self, k=1):
        return self.toks[min(self.p + k, len(self.toks) - 1)]

    def isop(self, text):
        return self.t.kind in ('op', 'kw') and self.t.text == text

    def accept(self, text):
        if self.isop(text):
            self.p += 1
            return True
        return False

    def expect(self, text):
        if not self.accept(text):
            raise ParseError('line %d: expected %r, found %r' % (self.t.line, text, self.t.text))

    def name(self):
        if self.t.kind != 'name':
            raise ParseError('line %d: expected a name, found %r' % (self.t.line, self.t.text))
        tok = self.t
        self.p += 1
        return tok

    # -- scopes -------------------------------------------------------------------------------------------
    def push(self, fn=None):
        self.scope = Scope(self.scope, fn or self.fn)

    def pop(self):
        self.scope = self.scope.parent

    def declare(self, tok, kind='local'):
        d = Decl(tok.text, tok, self.scope, self.fn, kind)
        d.top = self.scope is self.main_scope
        self.scope.count += 1
        s, n = self.scope, 0
        while s is not None and s.fn is self.fn:     # locals alive at this point, in this function
            n += s.count
            s = s.parent
        d.alive = n
        self.scope.names[tok.text] = d
        self.decls.append(d)
        return d

    def lookup(self, name):
        s = self.scope
        while s:
            if name in s.names:
                return s.names[name]
            s = s.parent
        return None

    def ref(self, tok, write=False):
        d = self.lookup(tok.text)
        r = Ref(tok, d, self.fn, write)
        if d:
            d.refs.append(r)
        self.refs.append(r)
        return r

    # -- statements ---------------------------------------------------------------------------------------
    def block(self, until):
        while not (self.t.kind in ('kw', 'eof') and self.t.text in until) and self.t.kind != 'eof':
            self.stat()
            if self.t.kind in ('kw', 'eof') and self.t.text in until:
                break
        if self.t.kind == 'eof' and 'eof' not in until:
            raise ParseError('unexpected end of file')

    def scoped_block(self, until):
        self.push()
        self.block(until)
        self.pop()

    def stat(self):
        t = self.t
        if t.kind == 'op' and t.text == ';':
            self.p += 1
        elif t.kind == 'kw' and t.text == 'if':
            self.p += 1
            self.exp()
            self.expect('then')
            self.scoped_block(('elseif', 'else', 'end'))
            while self.isop('elseif'):
                self.p += 1
                self.exp()
                self.expect('then')
                self.scoped_block(('elseif', 'else', 'end'))
            if self.accept('else'):
                self.scoped_block(('end',))
            self.expect('end')
        elif t.kind == 'kw' and t.text == 'while':
            self.p += 1
            self.exp()
            self.expect('do')
            self.scoped_block(('end',))
            self.expect('end')
        elif t.kind == 'kw' and t.text == 'do':
            self.p += 1
            self.scoped_block(('end',))
            self.expect('end')
        elif t.kind == 'kw' and t.text == 'for':
            self.p += 1
            first = self.name()
            if self.isop('='):
                self.p += 1
                self.exp()
                self.expect(',')
                self.exp()
                if self.accept(','):
                    self.exp()
                self.expect('do')
                self.push()
                self.declare(first, 'for')
                self.block(('end',))
                self.pop()
            else:
                names = [first]
                while self.accept(','):
                    names.append(self.name())
                self.expect('in')
                self.explist()
                self.expect('do')
                self.push()
                for nm in names:
                    self.declare(nm, 'for')
                self.block(('end',))
                self.pop()
            self.expect('end')
        elif t.kind == 'kw' and t.text == 'repeat':
            self.p += 1
            self.push()
            self.block(('until',))
            self.expect('until')
            self.exp()          # the condition sees the block's locals
            self.pop()
        elif t.kind == 'kw' and t.text == 'function':
            self.p += 1
            base = self.name()
            self.ref(base, write=not (self.isop('.') or self.isop(':')))
            label = base.text
            is_method = False
            while self.isop('.') or self.isop(':'):
                is_method = self.t.text == ':'
                self.p += 1
                label += ('.' if not is_method else ':') + self.name().text
            self.body(label, is_method)
        elif t.kind == 'kw' and t.text == 'local':
            self.p += 1
            if self.accept('function'):
                nm = self.name()
                self.declare(nm, 'function')
                self.body(nm.text, False)
            else:
                names = [self.name()]
                self.attrib()
                while self.accept(','):
                    names.append(self.name())
                    self.attrib()
                if self.accept('='):
                    self.explist()
                for nm in names:
                    self.declare(nm)
        elif t.kind == 'kw' and t.text == 'return':
            self.p += 1
            if not (self.t.kind in ('kw', 'eof') and self.t.text in ('end', 'else', 'elseif', 'until', '<eof>')) \
                    and not self.isop(';'):
                self.explist()
            self.accept(';')
        elif t.kind == 'kw' and t.text == 'break':
            self.p += 1
        elif t.kind == 'kw' and t.text == 'goto':
            self.p += 2
        elif t.kind == 'op' and t.text == '::':
            self.p += 3
        else:
            self.exprstat()

    def attrib(self):
        if self.isop('<'):          # Lua 5.4 attribs are not used here
            raise ParseError('line %d: attribs not supported' % self.t.line)

    def exprstat(self):
        targets = []
        e = self.suffixedexp(want_target=True)
        targets.append(e)
        while self.accept(','):
            targets.append(self.suffixedexp(want_target=True))
        if self.accept('='):
            self.explist()
            for kind, r in targets:
                if kind == 'name':
                    r.write = True
                elif kind == 'field' and r is not None:
                    r.fwrite = True
        # else: a call statement

    def explist(self):
        self.exp()
        while self.accept(','):
            self.exp()

    # -- expressions --------------------------------------------------------------------------------------
    BINARY = {
        'or': 1, 'and': 2, '<': 3, '>': 3, '<=': 3, '>=': 3, '~=': 3, '==': 3, '..': 5, '+': 6, '-': 6,
        '*': 7, '/': 7, '%': 7, '^': 10,
    }
    RIGHT = {'..', '^'}

    def exp(self, limit=0):
        t = self.t
        if (t.kind == 'kw' and t.text == 'not') or (t.kind == 'op' and t.text in ('-', '#')):
            self.p += 1
            self.exp(8)
        else:
            self.simple()
        while True:
            t = self.t
            op = t.text if t.kind in ('op', 'kw') else None
            pr = self.BINARY.get(op)
            if pr is None or pr <= limit:
                break
            self.p += 1
            self.exp(pr - 1 if op in self.RIGHT else pr)

    def simple(self):
        t = self.t
        if t.kind in ('num', 'str'):
            self.p += 1
        elif t.kind == 'kw' and t.text in ('nil', 'true', 'false'):
            self.p += 1
        elif t.kind == 'op' and t.text == '...':
            self.p += 1
        elif t.kind == 'kw' and t.text == 'function':
            self.p += 1
            self.body('<anon>', False)
        elif t.kind == 'op' and t.text == '{':
            self.table()
        else:
            self.suffixedexp()

    def suffixedexp(self, want_target=False):
        t = self.t
        if t.kind == 'name':
            self.p += 1
            r = self.ref(t)
            result = ('name', r)
            base = r
        elif t.kind == 'op' and t.text == '(':
            self.p += 1
            self.exp()
            self.expect(')')
            result = ('other', None)
            base = None
        else:
            raise ParseError('line %d: unexpected %r' % (t.line, t.text))
        while True:
            t = self.t
            if t.kind == 'op' and t.text == '.':
                self.p += 1
                self.name()
                result = ('field', base)
            elif t.kind == 'op' and t.text == '[':
                self.p += 1
                self.exp()
                self.expect(']')
                result = ('field', base)
            elif t.kind == 'op' and t.text == ':':
                self.p += 1
                self.name()
                self.args()
                result = ('other', None)
                base = None
            elif (t.kind == 'op' and t.text in ('(', '{')) or t.kind == 'str':
                self.args()
                result = ('other', None)
                base = None
            else:
                break
        return result

    def args(self):
        t = self.t
        if t.kind == 'str':
            self.p += 1
        elif t.kind == 'op' and t.text == '{':
            self.table()
        else:
            self.expect('(')
            if not self.isop(')'):
                self.explist()
            self.expect(')')

    def table(self):
        self.expect('{')
        while not self.isop('}'):
            if self.t.kind == 'op' and self.t.text == '[':
                self.p += 1
                self.exp()
                self.expect(']')
                self.expect('=')
                self.exp()
            elif self.t.kind == 'name' and self.peek().kind == 'op' and self.peek().text == '=':
                self.p += 2          # a key, not a reference
                self.exp()
            else:
                self.exp()
            if not (self.accept(',') or self.accept(';')):
                break
        self.expect('}')

    def body(self, label, is_method):
        fn = Fn(self.fn, label, self.t.line)
        fn.top = fn if self.fn is self.main else self.fn.top
        self.fns.append(fn)
        saved = self.fn
        self.fn = fn
        self.push(fn)
        self.expect('(')
        if is_method:
            d = Decl('self', self.t, self.scope, fn, 'param')
            self.scope.names['self'] = d
            self.decls.append(d)
        if not self.isop(')'):
            while True:
                if self.accept('...'):
                    break
                self.declare(self.name(), 'param')
                if not self.accept(','):
                    break
        self.expect(')')
        self.block(('end',))
        self.expect('end')
        self.pop()
        self.fn = saved


def line_of(src, pos):
    return src.text.count('\n', 0, pos) + 1


def report(path, show_globals=False):
    text = open(path, encoding='utf-8').read()
    src = Source(text)
    if show_globals:
        seen = {}
        for r in src.refs:
            if r.decl is None:
                seen.setdefault((r.tok.text, 'write' if r.write else 'read'), []).append(r.tok.line)
        for (name, kind), lines in sorted(seen.items()):
            print('%-6s %-24s %d uses, first at line %d' % (kind, name, len(lines), lines[0]))
        return
    tops = [d for d in src.decls if d.top]
    worst = {}
    for d in src.decls:
        if d.alive > worst.get(id(d.fn), (0, None))[0]:
            worst[id(d.fn)] = (d.alive, d.fn)
    top3 = sorted(worst.values(), key=lambda x: -x[0])[:3]
    print('most locals alive at once: ' + ', '.join('%d in %s (line %d)' % (n, f.name, f.line) for n, f in top3))
    print('%d file-level locals' % len(tops))
    for d in tops:
        users = {}
        for r in d.refs:
            f = r.fn.top.name if r.fn.top else '<main>'
            users[f] = users.get(f, 0) + 1
        print('%4d %-18s %-9s %3d uses in %2d places' % (d.tok.line, d.name, d.kind, len(d.refs), len(users)))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    report(sys.argv[1], '--globals' in sys.argv)
