"""Words of a text, the accepted forms of a sentence, and the mistakes between them."""
import re
import unicodedata
from pathlib import Path

# Letters and digits in a row, and an apostrophe between two of them. A sign of
# money or % is read aloud, so it is a word, too. Everything else doesn't count.
WORD = re.compile(r"[€$£%]|[^\W_]+(?:'[^\W_]+)*")
GROUP = re.compile(r"\{([^{}]*)\}")


def words(text: str) -> list:
    """In small letters."""
    return WORD.findall(re.sub("[’‘ʼ`]", "'", unicodedata.normalize("NFC", text)).lower())


def said(accepted: str) -> str:
    """The sentence as the person reads it: the first form of every place."""
    return GROUP.sub(lambda group: group[1].split("|")[0], accepted)


def pieces(accepted: str) -> list:
    """The sentence as a row of places, each with all its right forms."""
    parts, at = [], 0
    for group in GROUP.finditer(accepted):
        parts += [[words(accepted[at:group.start()])], [words(form) for form in group[1].split("|")]]
        at = group.end()
    return parts + [[words(accepted[at:])]]


def mistakes(accepted: str, text: str) -> tuple:
    """The fewest wrong, missing and invented words, whichever forms fit best, and where they are."""
    typed = words(text)
    # For every beginning of the typed text: how many mistakes, and the places that differ.
    row = [(n, tuple(("", word) for word in typed[:n])) for n in range(len(typed) + 1)]
    for forms in pieces(accepted):
        ends = []
        for form in forms:
            now = row
            for word in form:
                new = [_and(now[0], word, "")]
                for n, heard in enumerate(typed, 1):
                    step = now[n - 1] if word == heard else _and(now[n - 1], word, heard)
                    new.append(min(step, _and(now[n], word, ""), _and(new[n - 1], "", heard), key=_first))
                now = new
            ends.append(now)
        row = [min(states, key=_first) for states in zip(*ends)]
    return row[-1]


def _first(state):
    return state[0]


def _and(state, right, heard):
    return state[0] + 1, state[1] + ((right, heard),)


def read_accepted(path: Path) -> dict:
    """The lines of the list by the words that are said, so that a stop more or less doesn't matter."""
    lines = [line.strip() for line in path.read_text(encoding="utf-8").splitlines()]
    lines = [line for line in lines if line and not line.startswith("#")]
    found = {tuple(words(said(line))): line for line in lines}
    if len(found) != len(lines):
        raise SystemExit(f"{path.name} has a sentence twice")
    return found
