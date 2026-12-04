"""
Pure text helpers for search (no database): normalisation, synonym expansion, tsquery building, query
understanding ("black jeans under 50k"), trigram similarity for did-you-mean, and title highlighting.

Everything here works on *normalised* text: lowercase, accents folded, punctuation → space, whitespace
collapsed, and money shorthand ("50k", "50,000", "1.5m") written out as digits. Documents are normalised the
same way before they are indexed, so both sides always agree.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field

_NUM_GROUPED = re.compile(r"(?<![\w.,])(\d{1,3}(?:[,.]\d{3})+)(?![\w,]|\.\d)")
_NUM_SUFFIX = re.compile(r"(?<![\w.])(\d+(?:[.,]\d+)?)\s?(k|m)(?![a-z])")
_WORD = re.compile(r"[^\W_]+", re.UNICODE)


def fold(s: str) -> str:
    """Lowercase and strip accents ("Café" → "cafe"), keeping punctuation."""
    s = unicodedata.normalize("NFKD", s or "")
    return "".join(c for c in s if not unicodedata.combining(c)).lower()


def expand_numbers(s: str) -> str:
    """"50,000" → "50000", "50k" → "50000", "1.5m" → "1500000" (on folded text)."""
    s = _NUM_GROUPED.sub(lambda m: re.sub(r"[,.]", "", m.group(1)), s)

    def suffix(m: re.Match) -> str:
        n = float(m.group(1).replace(",", "."))
        return str(int(round(n * (1000 if m.group(2) == "k" else 1_000_000))))

    return _NUM_SUFFIX.sub(suffix, s)


def normalize(s: str) -> str:
    """Folded, numbers expanded, punctuation → space, single spaces."""
    return " ".join(_WORD.findall(expand_numbers(fold(s))))


def tokens(s: str) -> list[str]:
    return normalize(s).split()


# ---------------------------------------------------------------- synonyms
class Synonyms:
    """Two-way groups. `alternatives("gauni")` → {"dress"}; phrases ("rangi ya mdomo") match as a unit."""

    def __init__(self, groups: list[list[str]]):
        self._alt: dict[str, set[str]] = {}
        self.max_len = 1
        for g in groups:
            terms = {normalize(t) for t in g if normalize(t)}
            for t in terms:
                self._alt.setdefault(t, set()).update(terms - {t})
                self.max_len = max(self.max_len, len(t.split()))

    def alternatives(self, term: str) -> set[str]:
        return self._alt.get(term, set())

    def terms(self) -> set[str]:
        return set(self._alt)

    def units(self, toks: list[str]) -> list[tuple[str, set[str]]]:
        """Greedy longest match of synonym phrases over the token list → [(unit, alternatives)]."""
        out: list[tuple[str, set[str]]] = []
        i = 0
        while i < len(toks):
            for n in range(min(self.max_len, len(toks) - i), 0, -1):
                cand = " ".join(toks[i : i + n])
                if n == 1 or cand in self._alt:
                    out.append((cand, self.alternatives(cand)))
                    i += n
                    break
        return out


def _ts_operand(term: str, prefix: bool) -> str:
    words = term.split()
    if len(words) == 1:
        return words[0] + (":*" if prefix and len(words[0]) >= 2 else "")
    return "(" + " <-> ".join(words) + ")"


def tsquery(units: list[tuple[str, set[str]]], *, expand: bool, prefix_last: bool = True) -> str:
    """Raw tsquery text: units AND-ed; with `expand`, each unit OR-ed with its synonyms. Operands are
    normalised words only (letters/digits), so the string is always valid and injection-free."""
    parts = []
    for i, (u, alts) in enumerate(units):
        last = prefix_last and i == len(units) - 1
        ops = [_ts_operand(u, last)]
        if expand:
            ops += [_ts_operand(a, False) for a in sorted(alts)]
        parts.append(ops[0] if len(ops) == 1 else "(" + " | ".join(ops) + ")")
    return " & ".join(parts)


# ---------------------------------------------------------------- query understanding
DEPARTMENTS = {
    "women": "women", "woman": "women", "womens": "women", "ladies": "women", "lady": "women", "wanawake": "women", "mwanamke": "women", "female": "women",
    "men": "men", "man": "men", "mens": "men", "wanaume": "men", "mwanaume": "men", "male": "men",
    "kids": "kids", "kid": "kids", "children": "kids", "watoto": "kids", "mtoto": "kids", "boys": "kids", "girls": "kids",
}
_MAX_WORDS = r"under|below|less than|cheaper than|max|maximum|up to|upto|within|chini ya|isiyozidi|si zaidi ya"
_MIN_WORDS = r"over|above|more than|at least|min|minimum|zaidi ya|kuanzia|juu ya"
_CURRENCY = r"(?:tsh|tzs|sh|shs|shilingi)?"
_PRICE_MAX = re.compile(rf"(?:^|\s)(?:{_MAX_WORDS})\s+{_CURRENCY}\s*(\d+)(?:\s+{_CURRENCY})?(?=\s|$)")
_PRICE_MIN = re.compile(rf"(?:^|\s)(?:{_MIN_WORDS})\s+{_CURRENCY}\s*(\d+)(?:\s+{_CURRENCY})?(?=\s|$)")
_PRICE_RANGE = re.compile(rf"(?:^|\s)(?:between\s+|kati ya\s+)?{_CURRENCY}\s*(\d+)\s*(?:-|to|and|hadi|mpaka|na)\s*{_CURRENCY}\s*(\d+)(?:\s+{_CURRENCY})?(?=\s|$)")
_SIZE_WORD = re.compile(r"(?:^|\s)(?:size|saizi|sz|uk|eu|us|no)\s+([a-z0-9]{1,4})(?=\s|$)")
_FREE_SIZES = {"xxs", "xs", "xl", "xxl", "xxxl", "2xl", "3xl", "4xl"}
MIN_PRICE_UNIT = 1000  # TZS: "under 50" is a size or a typo, not a price


@dataclass
class Vocab:
    """Catalogue words the parser can recognise, all keys normalised."""

    colors: dict[str, str] = field(default_factory=dict)  # "black" → "Black" (option value)
    sizes: dict[str, str] = field(default_factory=dict)  # "xl" → "XL"
    brands: dict[str, tuple[str, str]] = field(default_factory=dict)  # "kanga house" → (slug, name)
    categories: dict[str, list[tuple]] = field(default_factory=dict)  # "jeans" → [(slug, name, department, depth)]
    words: set[str] = field(default_factory=set)  # title/brand/category words + synonyms + popular queries (did-you-mean)


@dataclass
class Parsed:
    text: str  # what is left for full-text search (normalised)
    filters: dict[str, str]  # params for apply_filters
    understood: list[dict]  # [{key, value, label}] for removable chips


def _fmt(n: int) -> str:
    return f"{n:,}"


def parse_query(raw: str, vocab: Vocab, synonyms: Synonyms, *, skip: set[str] | None = None, locale: str = "en") -> Parsed:
    """Pull structured filters out of the query. Keys: colors, sizes, price, department, category, brand.
    A key in `skip` (a chip the shopper removed) is still recognised and cut from the text, but not applied."""
    skip = skip or set()
    sw = locale == "sw"
    s = " " + " ".join(re.sub(r"[^\w\s-]", " ", expand_numbers(fold(raw))).split()) + " "
    filters: dict[str, str] = {}
    understood: list[dict] = []

    def cut(m: re.Match) -> None:
        nonlocal s
        s = s[: m.start()] + " " + s[m.end() :]

    def keep_chip(key: str, f: dict, chip: dict) -> None:
        if key not in skip:
            filters.update(f)
            understood.append(chip)

    # Prices and sizes are recognised even when their chip was removed, so the words still leave the text.
    if (m := _PRICE_RANGE.search(s)) and min(int(m.group(1)), int(m.group(2))) >= MIN_PRICE_UNIT:
        lo, hi = sorted((int(m.group(1)), int(m.group(2))))
        keep_chip("price", {"minPrice": str(lo), "maxPrice": str(hi)}, {"key": "price", "value": f"{lo}-{hi}", "label": f"{_fmt(lo)} – {_fmt(hi)}"})
        cut(m)
    else:
        if (m := _PRICE_MAX.search(s)) and int(m.group(1)) >= MIN_PRICE_UNIT:
            keep_chip("price", {"maxPrice": m.group(1)}, {"key": "price", "value": f"-{m.group(1)}", "label": ("Chini ya " if sw else "Under ") + _fmt(int(m.group(1)))})
            cut(m)
        if (m := _PRICE_MIN.search(s)) and int(m.group(1)) >= MIN_PRICE_UNIT:
            keep_chip("price", {"minPrice": m.group(1)}, {"key": "price", "value": f"{m.group(1)}-", "label": ("Zaidi ya " if sw else "Over ") + _fmt(int(m.group(1)))})
            cut(m)
    found: list[str] = []
    while (m := _SIZE_WORD.search(s)) and m.group(1) in vocab.sizes:
        found.append(vocab.sizes[m.group(1)])
        cut(m)
    rest = []
    for t in s.split():
        if t in _FREE_SIZES and t in vocab.sizes:
            found.append(vocab.sizes[t])
        else:
            rest.append(t)
    s = " " + " ".join(rest) + " "
    if found and "sizes" not in skip:
        filters["sizes"] = ",".join(dict.fromkeys(found))
        understood += [{"key": "sizes", "value": v, "label": ("Saizi " if sw else "Size ") + v} for v in dict.fromkeys(found)]

    toks = normalize(s).split()
    keep: list[str] = []
    colors: list[str] = []
    dept: str | None = None

    def colour_values(word: str) -> list[str]:
        # "black" also means "Washed black" and "Black stripe"; "nyeusi" means whatever "black" means.
        out: list[str] = []
        for w in [word, *sorted(synonyms.alternatives(word))]:
            if w in vocab.colors:  # only a real colour name counts ("washed" alone is not a colour)
                out += [val for key, val in vocab.colors.items() if w in key.split()]
        return list(dict.fromkeys(out))

    colour_chips: list[tuple[str, str]] = []
    for t in toks:
        vals = colour_values(t)
        if vals and "colors" in skip:
            continue
        if vals:
            colors += vals
            label = vocab.colors.get(t) or next((vocab.colors[a] for a in sorted(synonyms.alternatives(t)) if a in vocab.colors), t.title())
            colour_chips.append((",".join(vals), label))
        elif dept is None and t in DEPARTMENTS:
            if "department" not in skip:
                dept = DEPARTMENTS[t]
        else:
            keep.append(t)
    if colors:
        filters["colors"] = ",".join(dict.fromkeys(colors))
        understood += [{"key": "colors", "value": v, "label": label} for v, label in colour_chips]
    if dept:
        filters["department"] = dept
        labels = {"women": ("Women", "Wanawake"), "men": ("Men", "Wanaume"), "kids": ("Kids", "Watoto")}[dept]
        understood.append({"key": "department", "value": dept, "label": labels[1] if sw else labels[0]})

    text = " ".join(keep)
    if "brand" not in skip and text:
        for name in sorted(vocab.brands, key=len, reverse=True):
            if re.search(rf"(?:^|\s){re.escape(name)}(?:\s|$)", text):
                slug, label = vocab.brands[name]
                filters["brand"] = slug
                understood.append({"key": "brand", "value": slug, "label": label})
                text = " ".join(re.sub(rf"(?:^|\s){re.escape(name)}(?:\s|$)", " ", f" {text} ").split())
                break
    if "category" not in skip and text:
        words = text.split()
        for n in range(min(4, len(words)), 0, -1):
            hit = None
            for i in range(len(words) - n + 1):
                phrase = " ".join(words[i : i + n])
                opts = vocab.categories.get(phrase, [])
                if dept:
                    opts = [o for o in opts if o[2] == dept] or ([] if len(opts) > 1 else opts)
                # Broad categories ("viatu" → Shoes) and department + category ("women jeans") become filters;
                # a leaf name alone ("jeans", "dresses") stays text, which already matches category names.
                if len(opts) == 1 and (dept or (opts[0][3] == 0 and (n < len(words) or understood))):
                    hit = (i, n, opts[0])
                    break
            if hit:
                i, n, (slug, label, *_rest) = hit
                filters["category"] = slug
                understood.append({"key": "category", "value": slug, "label": label})
                if dept:  # the category already says it
                    filters.pop("department", None)
                    understood = [u for u in understood if u["key"] != "department"]
                text = " ".join(words[:i] + words[i + n :])
                break
    return Parsed(text=text, filters=filters, understood=understood)


# ---------------------------------------------------------------- did-you-mean
def trigrams(w: str) -> set[str]:
    s = f"  {w} "
    return {s[i : i + 3] for i in range(len(s) - 2)}


def similarity(a: str, b: str) -> float:
    """pg_trgm-style similarity of two words."""
    ta, tb = trigrams(a), trigrams(b)
    return len(ta & tb) / len(ta | tb) if ta and tb else 0.0


def correct(text: str, vocab_words: set[str], *, threshold: float = 0.3) -> str | None:
    """Replace words the catalogue has never seen with their closest known word. None when nothing changes."""
    out, changed = [], False
    for t in text.split():
        if t in vocab_words or len(t) < 3 or t.isdigit():
            out.append(t)
            continue
        best, score = None, threshold
        tt = trigrams(t)
        for w in vocab_words:
            if abs(len(w) - len(t)) > 3 or " " in w:
                continue
            tw = trigrams(w)
            sc = len(tt & tw) / len(tt | tw)
            if sc > score or (sc == score and best is not None and len(w) < len(best)):
                best, score = w, sc
        if best:
            out.append(best)
            changed = True
        else:
            out.append(t)
    return " ".join(out) if changed else None


# ---------------------------------------------------------------- highlight
def highlight(title: str, terms: set[str]) -> list[list[int]]:
    """[[start, end], …] spans of `title` whose words start with a query term (accent/case-insensitive)."""
    if not title or not terms:
        return []
    folded = "".join(fold(c)[:1] or c for c in title)  # 1:1 with the original's characters
    spans: list[list[int]] = []
    for m in re.finditer(r"[^\W_]+", folded):
        w = m.group(0)
        if any(w.startswith(t) or (len(w) >= 4 and t.startswith(w)) for t in terms if len(t) >= 2):
            spans.append([m.start(), m.end()])  # the whole word: "dress" lights up "Dresses"
    return spans
