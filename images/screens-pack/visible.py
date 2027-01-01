"""Reads a pack's ui/server_form.json the way the client does for the self-test: which controls show
for a given title and button text, and what a bound text reads out of a button's text.

The client's expressions are small: a text less a literal (every copy taken out), a text joined to
the invisible reset with +, a cut of the first N bytes as '%.Ns' * text, and comparisons joined by
and, or and not.
"""
import re


def parse(tokens, at):
    token = tokens[at]
    if token == "(":
        at += 1
        if tokens[at] == "not":
            inner, at = parse(tokens, at + 1)
            return ("not", inner), at + 1
        left, at = parse(tokens, at)
        while tokens[at] != ")":
            op = tokens[at]
            right, at = parse(tokens, at + 1)
            left = (op, left, right)
        return left, at + 1
    return (("lit", token[1:-1]) if token.startswith("'") else ("var", token)), at + 1


def run(node, env):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "var":
        return env[node[1]]
    if kind == "not":
        return not run(node[1], env)
    left, right = run(node[1], env), run(node[2], env)
    if kind == "*":
        cut = re.fullmatch(r"%\.(\d+)s", left)
        if not cut:
            raise ValueError("a product that is not a cut: %r" % left)
        return right.encode()[:int(cut.group(1))].decode(errors="ignore")
    return {"-": lambda: left.replace(right, ""), "+": lambda: left + right, "=": lambda: left == right,
            "and": lambda: left and right, "or": lambda: left or right}[kind]()


def make(doc):
    """(holds, shows, read): evaluate an expression, whether a control shows, and the text an expression gives."""
    defined = {k.split("@")[0]: (k, v) for k, v in doc.items() if isinstance(v, dict)}

    def read(expr, env):
        tokens = re.findall(r"'[^']*'|\(|\)|[^\s()']+", expr)
        tree, end = parse(tokens, 0)
        if end != len(tokens):
            raise ValueError("trailing text in " + expr)
        return run(tree, env)

    def tests(key, node):
        found = [b["source_property_name"] for b in node.get("bindings", []) if b.get("target_property_name") == "#visible"]
        if "@server_form." in key:
            base = key.split("@server_form.")[1]
            found += tests(*defined[base]) if base in defined else []
        return found

    def shows(key, node, env):
        return all(read(t, env) for t in tests(key, node))

    return read, shows
