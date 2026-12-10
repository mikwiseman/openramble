# Built-in AI & Developer Term Pack Attribution

`dev-pack.tsv` is generated reproducibly by `scripts/build_dev_pack.py` from
permissively licensed open data sources only (no CC BY-SA, no non-commercial,
and no scraping-restricted sources).

## Pack Summary

- Total terms: **3,600**
- Terms with Russian Cyrillic spoken forms: **1,322**
- Acoustic boost tier (`B` flag): **194**
- Context-gated colliding terms (`C` flag): **59**
- Ordinary-word & phrase collision guards: **770**

## Sources & Licenses

| Source | License | Terms Contributed | URL |
|---|---|---:|---|
| OpenRamble curated AI & dev seed | MIT | 196 | `scripts/build_dev_pack.py` |
| models.dev | MIT | 1,100 | https://models.dev/api.json |
| LiteLLM model catalog | MIT | 450 | https://github.com/BerriAI/litellm |
| Wikidata (programming languages, DBMS, software) | CC0 1.0 | 520 | https://query.wikidata.org/sparql |
| npm-high-impact | MIT | 1,334 | https://github.com/wooorm/npm-high-impact |
| CMU Pronouncing Dictionary (collision filter only) | BSD-2-Clause | filter | https://github.com/cmusphinx/cmudict |
