#!/usr/bin/env python3
"""Build the offline OpenRamble AI & developer term pack (EN + RU spoken forms).

Permissible open sources ONLY (ZERO CC BY-SA or restricted sources):
  1. models.dev API (MIT)            https://models.dev/api.json
  2. LiteLLM model catalog (MIT)     https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json
  3. npm-high-impact (MIT)           https://raw.githubusercontent.com/wooorm/npm-high-impact/main/lib/top.js
  4. Wikidata SPARQL (CC0 1.0)       https://query.wikidata.org/sparql
  5. CMU Pronouncing Dict (BSD-2)    https://raw.githubusercontent.com/cmusphinx/cmudict/master/cmudict.dict
  6. OpenRamble curated AI/dev seed  (MIT, defined in this script)

Output:
  Packages/DictationCore/Sources/DictationCore/Resources/dev-pack.tsv
  Packages/DictationCore/Sources/DictationCore/Resources/DEV-PACK-ATTRIBUTION.md

Both Swift (`DictationCore`) and Rust (`core/ramble-text`) read the exact same
`dev-pack.tsv` file so the two implementations never drift.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_TSV = ROOT / "Packages/DictationCore/Sources/DictationCore/Resources/dev-pack.tsv"
OUT_ATTR = ROOT / "Packages/DictationCore/Sources/DictationCore/Resources/DEV-PACK-ATTRIBUTION.md"

USER_AGENT = "OpenRamble-DevPackBuilder/1.0 (https://openramble.com)"

SOURCES = {
    "models_dev": ("https://models.dev/api.json", "MIT"),
    "litellm": (
        "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json",
        "MIT",
    ),
    "npm_high_impact": (
        "https://raw.githubusercontent.com/wooorm/npm-high-impact/main/lib/top.js",
        "MIT",
    ),
    "cmudict": (
        "https://raw.githubusercontent.com/cmusphinx/cmudict/master/cmudict.dict",
        "BSD-2-Clause",
    ),
    "wikidata": ("https://query.wikidata.org/sparql", "CC0-1.0"),
}

# Topic clusters and their context-gate keywords (lowercase words).
# Keep these strictly technical / domain-specific so ordinary prose never triggers them.
CLUSTERS: dict[str, list[str]] = {
    "ai": [
        "model", "models", "llm", "llms", "agent", "agents", "prompt", "prompts",
        "weights", "tokens", "token", "tokenizer", "inference", "benchmark", "benchmarks",
        "finetune", "training", "checkpoint", "quantized", "gguf", "mlx", "ollama",
        "alibaba", "anthropic", "openai", "deepmind", "reasoning", "context", "parameters",
        "embedding", "embeddings", "transformer", "transducer", "conformer", "diffusion",
        "eval", "evals", "dataset", "datasets", "huggingface", "vllm", "sglang",
        "модель", "модели", "нейросеть", "нейросети", "промпт", "агент", "агенты",
        "веса", "токен", "токены", "инференс", "файнтюн", "обучение", "датасет",
    ],
    "dev": [
        "code", "coding", "build", "builds", "app", "apps", "project", "repo", "repository",
        "git", "branch", "commit", "merge", "rebase", "deploy", "deployment", "release",
        "server", "client", "test", "tests", "failing", "function", "script", "package",
        "library", "framework", "sdk", "cli", "api", "database", "query", "bug", "fix",
        "debug", "compile", "compiler", "xcode", "ios", "macos", "android", "linux",
        "beta", "upload", "install", "docker", "container", "cluster", "machine",
        "gpu", "cpu", "tools", "plugin", "workflow", "editor", "terminal", "ide",
        "pull", "request", "endpoint", "backend", "frontend", "staging", "production",
        "код", "билд", "релиз", "деплой", "сервер", "ветка", "коммит", "тест", "тесты",
        "проект", "приложение", "функция", "баг", "фикс", "репозиторий", "скрипт",
        "библиотека", "фреймворк", "терминал", "редактор", "бэкенд", "фронтенд",
    ],
    "audio": [
        "voice", "voices", "speech", "audio", "clips", "clip", "transcript", "transcription",
        "dictation", "dictate", "tts", "asr", "stt", "microphone", "podcast", "speaker",
        "wav", "pcm", "whisper", "parakeet", "elevenlabs",
        "голос", "аудио", "диктовка", "транскрипт", "речь", "микрофон",
    ],
    "cloud": [
        "machine", "machines", "gpu", "gpus", "server", "servers", "instance", "instances",
        "cluster", "deploy", "hosting", "rent", "cloud", "bucket", "cdn", "dns", "worker",
        "workers", "edge", "region", "kubernetes", "docker", "terraform", "vps",
        "сервер", "машина", "кластер", "хостинг", "облако", "контейнер",
    ],
    "web": [
        "react", "typescript", "javascript", "css", "html", "dom", "browser", "frontend",
        "backend", "component", "components", "bundle", "bundler", "npm", "pnpm", "yarn",
        "node", "nextjs", "vite", "tailwind", "webpack", "eslint", "prettier", "api",
        "graphql", "rest", "webhook", "ssr", "spa", "router", "state",
        "фронтенд", "браузер", "компонент", "пакет", "бандлер",
    ],
    "data": [
        "database", "sql", "query", "queries", "table", "schema", "index", "warehouse",
        "pipeline", "dataframe", "parquet", "analytics", "metrics", "telemetry", "kafka",
        "stream", "streaming", "cache", "redis", "postgres", "sqlite", "vector",
        "база", "запрос", "таблица", "кэш", "аналитика", "метрики",
    ],
    "product": [
        "launch", "launching", "product", "startup", "users", "release", "app", "maker",
        "upvote", "demo", "landing", "beta", "ship", "shipping", "saas", "pricing",
        "запуск", "продукт", "стартап", "релиз", "лендинг",
    ],
    "lang": [
        "code", "coding", "compile", "compiler", "runtime", "syntax", "type", "types",
        "async", "crate", "crates", "cargo", "package", "script", "library", "sdk",
        "binary", "memory", "thread", "swift", "rust", "python", "typescript", "golang",
        "код", "компилятор", "язык", "скрипт", "типы", "пакет",
    ],
}

# Ordinary English & Russian words / common multi-word phrases that MUST NEVER be
# rewritten blindly without context-gate evidence.
CURATED_COMMON_WORDS: set[str] = {
    # Sound-alike traps from terms-probe & dictionary.md
    "queen", "quinn", "gwen", "quint", "gwen 3", "quinn 3", "quint 3", "queen 3",
    "cloud", "codecs", "codec", "opposed", "hand",
    "test flight", "11 labs", "eleven labs", "hugging face", "cloud code", "clone code",
    "closed code", "clawed code", "product hand", "product on", "open ramble",
    "face time", "power point", "air drop", "drop box", "you tube", "linked in",
    "whats app", "one plus", "type less", "mid journey", "cloud flare", "sound cloud",
    "red mad robot", "anti war", "roll back", "front end", "back end", "code review",
    "playwright", "puppeteer", "telegram", "wiseman",
    # Colliding brand/tech names that are real English words
    "cursor", "codex", "opus", "claude", "gemini", "llama", "mistral", "whisper",
    "parakeet", "rust", "swift", "go", "linear", "notion", "slack", "sentry",
    "sparkle", "spark", "ray", "warp", "next", "bun", "echo", "solid", "astro",
    "electron", "canvas", "prism", "sage", "nova", "coral", "aria", "delta",
    "alpha", "beta", "sigma", "omega", "atlas", "forge", "anvil", "foundry",
    "beacon", "compass", "horizon", "pulse", "flux", "drift", "glide", "sprint",
    "bolt", "arc", "zed", "ruff", "dart", "ruby", "perl", "bash", "fish",
    "crystal", "amber", "opal", "jade", "meteor", "ember", "phoenix", "rocket",
    "tower", "hyper", "ring", "diesel", "tonic", "chrono", "modal", "replicate",
    "together", "fireworks", "perplexity", "runway", "sora", "stability", "cohere",
    "scale", "render", "railway", "fly", "neon", "planet", "convex", "clerk",
    "resend", "postmark", "paddle", "stripe", "figma", "sketch", "framer", "spline",
    "loom", "pitch", "coda", "craft", "bear", "things", "obsidian", "roam",
    "ghost", "hugo", "gatsby", "parcel", "rollup", "turbo", "biome", "rome",
    "node", "express", "nest", "spring", "rails", "flask", "tornado", "bottle",
    "falcon", "celery", "airflow", "beam", "storm", "druid", "presto", "hive",
    "pig", "impala", "chroma", "pinecone", "pandas", "polars", "torch", "flax",
    "haiku", "sonnet", "titan", "granite", "canary", "oracle", "vagrant", "chef",
    "puppet", "packer", "vault", "consul", "nomad", "envoy", "caddy", "varnish",
    "squid", "pulsar", "dragonfly", "athena", "glue", "lambda", "bedrock", "vertex",
    "azure", "vast", "together", "open", "green", "fast", "task",
    "model", "agent", "agents", "voice", "build", "builds", "test", "tests",
    "code", "project", "server", "client", "research", "license", "licence",
    "weights", "clips", "machine", "launch", "function", "space", "cache",
    "alert", "branch", "merge", "release", "review", "staging", "production",
    "deploy", "commit", "rollback", "endpoint", "script", "query", "table",
    "index", "stream", "vector", "memory", "thread", "signal", "queue", "stack",
    "heap", "graph", "tree", "node", "edge", "path", "link", "root", "shell",
    "pipe", "socket", "port", "host", "domain", "route", "proxy", "bridge",
    "gateway", "mesh", "pod", "helm", "chart", "image", "layer", "volume",
    "secret", "token", "key", "hash", "salt", "seed", "nonce", "digest",
    "cipher", "curve", "prime", "matrix", "tensor", "kernel", "shader", "frame",
    "pixel", "mesh", "sprite", "scene", "stage", "camera", "light", "shadow",
    "wave", "tone", "chord", "beat", "tempo", "gain", "filter", "delay", "reverb",
    "check", "clean", "copy", "cut", "diff", "find", "grep", "head", "join",
    "kill", "less", "list", "load", "lock", "log", "make", "map", "match",
    "more", "move", "nice", "pack", "page", "parse", "patch", "ping", "plan",
    "play", "plot", "pull", "push", "read", "run", "save", "scan", "search",
    "send", "serve", "set", "show", "sign", "sleep", "slice", "sort", "split",
    "start", "stat", "step", "stop", "store", "strip", "sync", "tag", "tail",
    "tap", "time", "touch", "trace", "track", "trim", "type", "undo", "view",
    "wait", "wake", "walk", "watch", "wipe", "work", "wrap", "write", "yield",
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight",
    "nine", "ten", "eleven", "twelve", "twenty", "hundred", "thousand",
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    "january", "february", "march", "april", "may", "june", "july", "august",
    "september", "october", "november", "december",
    "auto", "core", "base", "plus", "mini", "nano", "micro", "mega", "ultra",
    "super", "pro", "max", "air", "lite", "studio", "cloud", "labs", "flow",
    "chat", "mail", "docs", "notes", "drive", "maps", "meet", "forms", "sites",
    "pages", "books", "music", "video", "audio", "photo", "photos", "files",
    "store", "market", "hub", "lab", "box", "kit", "sdk", "cli", "api", "app",
    "web", "net", "dev", "ops", "bot", "ai", "ml", "dl", "rl", "nlp", "cv",
    # Common Russian ordinary words that collide with tech terms
    "куда", "питон", "редис", "докер", "раст", "свифт", "курсор", "кодекс", "лама",
    "мистраль", "коммит", "деплой", "центре", "теплый", "тёплый", "комета",
    "призма", "искра", "луч", "эхо", "атлас", "кузница", "пульс", "дуга",
    "рубин", "жемчуг", "янтарь", "кристалл", "феникс", "ракета", "башня",
    "кольцо", "дизель", "тоник", "призрак", "медведь", "вещи", "облако",
    "королева", "рука", "лицо", "охота", "полет", "полёт", "тест", "код",
    "модель", "агент", "голос", "текст", "файл", "папка", "окно", "кнопка",
    "экран", "ветка", "сборка", "релиз", "обзор", "поток", "ядро", "узел",
    "сеть", "порт", "ключ", "токен", "образ", "слой", "секрет", "фильтр",
    "буфер", "стек", "куча", "дерево", "граф", "путь", "ссылка", "корень",
    "мост", "шлюз", "схема", "таблица", "индекс", "запрос", "кэш", "память",
    "нить", "сигнал", "очередь", "гости", "весы", "веса", "искра", "волна",
    "кадр", "сцена", "свет", "тень", "камера", "звук", "шум", "пауза",
    "старт", "стоп", "шаг", "цикл", "блок", "поле", "форма", "список",
    "карта", "класс", "метод", "тип", "вид", "имя", "дата", "время", "год",
    "день", "час", "мир", "дом", "город", "путь", "слово", "дело", "работа",
    "люди", "человек", "жизнь", "место", "часть", "номер", "группа", "команда",
    "проект", "система", "программа", "машина", "сервер", "клиент", "данные",
    "сайт", "почта", "письмо", "чат", "бот", "игра", "книга", "фильм", "музыка",
    "видео", "фото", "картинка", "цвет", "размер", "вес", "сила", "скорость",
    "цена", "деньги", "рынок", "банк", "счет", "счёт", "карта", "план", "цель",
    "идея", "мысль", "вопрос", "ответ", "причина", "результат", "проблема",
    "ошибка", "решение", "задача", "тема", "пример", "случай", "способ",
    "уровень", "статус", "режим", "формат", "версия", "модуль", "пакет",
}

# Curated high-signal AI & developer seed terms:
# (written, cluster, boost_eligible, force_colliding, en_spoken, ru_spoken, extra_keywords)
CURATED_SEED: list[tuple[str, str, bool, bool, list[str], list[str], list[str]]] = [
    # --- Top AI Models & Families ---
    ("Qwen", "ai", True, False,
     ["quen", "kwen", "quinn", "gwen", "queen", "quint"],
     ["квен", "квэн"],
     ["3", "2.5", "32b", "72b", "alibaba", "deepseek", "gemini", "claude", "llama", "mistral", "ollama", "model", "models", "weights", "coder", "llm", "gguf"]),
    ("Qwen 3", "ai", False, False,
     ["quen3", "quint3", "gwen3", "quinn3", "quen 3", "quint 3", "gwen 3", "quinn 3", "queen 3"],
     ["квен3", "квен 3"],
     ["tested", "task", "fast", "model", "coder", "alibaba", "benchmark", "reasoning"]),
    ("Claude", "ai", True, True,
     ["claud", "clawed"],
     ["клод", "клауд"],
     ["anthropic", "sonnet", "opus", "haiku", "code", "compare", "gemini", "qwen", "gpt", "prompt", "agent"]),
    ("Claude Code", "ai", True, True,
     ["cloud code", "clawed code", "claud code", "clone code", "closed code"],
     ["клод код", "клауд код"],
     ["fix", "failing", "failure", "test", "agent", "terminal", "anthropic", "cli", "repo", "commit"]),
    ("Opus", "ai", True, True,
     [],
     ["опус"],
     ["claude", "anthropic", "agents", "agent", "research", "sonnet", "haiku", "model"]),
    ("Sonnet", "ai", True, True,
     [],
     ["сонет", "соннет"],
     ["claude", "anthropic", "opus", "haiku", "model", "coding"]),
    ("Haiku", "ai", True, True,
     [],
     ["хайку"],
     ["claude", "anthropic", "opus", "sonnet", "model", "fast"]),
    ("Gemini", "ai", True, True,
     [],
     ["джемини", "гемини"],
     ["google", "deepmind", "compare", "qwen", "claude", "flash", "pro", "model", "ultra"]),
    ("DeepSeek", "ai", True, False,
     ["deep seek"],
     ["дипсик", "дип сик"],
     ["r1", "v3", "v4", "model", "weights", "reasoning", "qwen", "llama"]),
    ("ChatGPT", "ai", True, False,
     ["chat gpt", "chat g p t"],
     ["чатгпт", "чат гпт", "чатджипити"],
     ["openai", "gpt", "prompt", "model"]),
    ("OpenAI", "ai", True, False,
     ["open ai", "open a i"],
     ["опенаи", "опен аи", "опэнаи"],
     ["gpt", "codex", "whisper", "sora", "api", "model"]),
    ("Anthropic", "ai", True, False,
     [],
     ["антропик"],
     ["claude", "opus", "sonnet", "haiku", "mcp", "model"]),
    ("DeepMind", "ai", True, False,
     ["deep mind"],
     ["дипмайнд", "дип майнд"],
     ["google", "gemini", "gemma", "alpha", "research"]),
    ("Codex", "ai", True, True,
     ["codecs"],
     ["кодекс"],
     ["agent", "agents", "wrote", "function", "openai", "code", "cli", "repo", "claude", "cursor"]),
    ("Llama", "ai", True, True,
     [],
     ["ллама", "лама"],
     ["meta", "model", "weights", "ollama", "gguf", "qwen", "mistral", "70b", "8b"]),
    ("Mistral", "ai", True, True,
     [],
     ["мистраль"],
     ["model", "weights", "codestral", "mixtral", "pixtral", "devstral", "llama", "qwen"]),
    ("Mixtral", "ai", True, False, [], ["микстраль"], ["mistral", "moe", "model"]),
    ("Codestral", "ai", True, False, ["code stral"], ["кодестраль"], ["mistral", "code", "model"]),
    ("Devstral", "ai", True, False, [], ["девстраль"], ["mistral", "agent", "model"]),
    ("Pixtral", "ai", True, False, [], ["пикстраль"], ["mistral", "vision", "model"]),
    ("Gemma", "ai", True, True, [], ["джемма", "гемма"], ["google", "model", "weights", "open", "ollama"]),
    ("Grok", "ai", True, False, [], ["грок"], ["xai", "model", "chat"]),
    ("xAI", "ai", True, False, ["x ai", "x a i"], ["иксаи"], ["grok", "model"]),
    ("Kimi", "ai", True, True, [], ["кими"], ["moonshot", "k2", "k3", "model", "coding"]),
    ("MiniMax", "ai", True, False, ["mini max"], ["минимакс"], ["model", "m2", "m3", "m4", "audio"]),
    ("Nemotron", "ai", True, False, [], ["немотрон"], ["nvidia", "parakeet", "model", "streaming"]),
    ("Cohere", "ai", True, True, [], ["кохир"], ["command", "embed", "rerank", "model", "api"]),
    ("Perplexity", "ai", True, True, [], ["перплексити"], ["search", "sonar", "ai", "model"]),
    ("Hugging Face", "ai", True, True,
     ["hugging face", "hooking face", "huggingface"],
     ["хаггингфейс", "хаггинг фейс", "хагингфейс"],
     ["weights", "model", "models", "license", "licence", "dataset", "hub", "transformers", "repo"]),
    ("Ollama", "ai", True, False, [], ["оллама"], ["local", "model", "gguf", "llama", "qwen", "run"]),
    ("vLLM", "ai", True, False, ["v llm", "v l l m"], ["вллм"], ["inference", "gpu", "serving", "model"]),
    ("SGLang", "ai", True, False, ["sg lang"], ["сгланг"], ["inference", "gpu", "serving", "vllm"]),
    ("LM Studio", "ai", True, False, ["lm studio"], ["лм студио"], ["local", "gguf", "model", "ollama"]),
    ("OpenRouter", "ai", True, False, ["open router"], ["опенроутер"], ["api", "models", "provider", "llm"]),
    ("Together AI", "ai", True, False, ["together ai"], ["тугезер аи"], ["inference", "api", "models"]),
    ("Fireworks AI", "ai", True, False, ["fireworks ai"], ["файрворкс аи"], ["inference", "api", "models"]),
    ("Groq", "ai", True, False, [], [], ["inference", "lpu", "fast", "api", "llama"]),
    ("Cerebras", "ai", True, False, [], ["церебрас"], ["inference", "wafer", "fast", "api", "gpu"]),
    ("SambaNova", "ai", True, False, ["samba nova"], ["самбанова"], ["inference", "api", "models"]),
    ("Baseten", "ai", True, False, ["base ten"], ["бейстен"], ["inference", "deploy", "gpu", "models"]),
    ("DeepInfra", "ai", True, False, ["deep infra"], ["дипинфра"], ["inference", "api", "models"]),
    ("Replicate", "ai", True, True, [], ["репликейт"], ["model", "api", "gpu", "inference", "run"]),
    ("Midjourney", "ai", True, True, ["mid journey"], ["миджорни"], ["image", "prompt", "generate", "art"]),
    ("Suno", "ai", True, False, [], ["суно"], ["music", "audio", "generate", "ai"]),
    ("Udio", "ai", True, False, [], ["удио"], ["music", "audio", "generate", "ai"]),
    ("Runway", "ai", True, True, [], ["ранвей"], ["video", "gen", "ai", "model"]),
    ("LangChain", "ai", True, False, ["lang chain"], ["ленгчейн", "лангчейн"], ["agent", "llm", "rag", "python"]),
    ("LangGraph", "ai", True, False, ["lang graph"], ["ленгграф"], ["agent", "workflow", "langchain"]),
    ("LlamaIndex", "ai", True, False, ["llama index"], ["ламаиндекс"], ["rag", "index", "llm"]),
    ("CrewAI", "ai", True, False, ["crew ai"], ["крюаи"], ["agents", "multi", "workflow"]),
    ("PydanticAI", "ai", True, False, ["pydantic ai"], ["пайдантикаи"], ["agent", "python", "pydantic"]),
    ("MCP", "ai", True, False,
     ["m c p", "m-c-p"],
     ["мцп", "эмсипи"],
     ["server", "servers", "tools", "agent", "agents", "claude", "protocol", "client"]),

    # --- Audio / Speech / Dictation ---
    ("OpenRamble", "audio", True, False,
     ["open ramble", "open rumble"],
     ["опенрамбл", "опен рамбл"],
     ["types", "say", "cursor", "dictation", "voice", "offline", "mac", "iphone", "android", "engine"]),
    ("Parakeet", "audio", True, True,
     ["paraclet", "paraclete", "parake"],
     ["паракит"],
     ["whisper", "compare", "clips", "tdt", "nvidia", "asr", "model", "voice", "speech"]),
    ("Whisper", "audio", True, True,
     [],
     ["виспер"],
     ["parakeet", "compare", "clips", "openai", "asr", "transcription", "model", "audio", "voice"]),
    ("ElevenLabs", "audio", True, True,
     ["11 labs", "eleven labs", "11-labs", "11labs"],
     ["элевенлабс", "илевенлабс", "элевен лабс"],
     ["voice", "voices", "tts", "audio", "speech", "scribe", "api", "clone"]),
    ("FastConformer", "audio", True, False,
     ["fast conformer"],
     ["фастконформер"],
     ["encoder", "parakeet", "asr", "nemo", "model"]),
    ("SentencePiece", "audio", True, False,
     ["sentence piece"],
     ["сентенспис"],
     ["tokenizer", "bpe", "vocab", "pieces", "tokens"]),
    ("WhisperKit", "audio", True, False, ["whisper kit"], ["висперкит"], ["coreml", "argmax", "asr", "ios"]),
    ("FluidAudio", "audio", True, False, ["fluid audio"], ["флюидаудио"], ["coreml", "parakeet", "neural", "asr"]),
    ("SuperWhisper", "audio", True, False, ["super whisper"], ["супервиспер"], ["dictation", "mac", "voice"]),
    ("VoiceInk", "audio", True, False, ["voice ink"], ["войсинк"], ["dictation", "mac", "parakeet"]),
    ("Wispr Flow", "audio", True, False, ["whisper flow", "wispr flow"], ["виспер флоу"], ["dictation", "voice", "canto"]),
    ("TypeWhisper", "audio", True, False, ["type whisper"], ["тайпвиспер"], ["dictation", "parakeet", "ctc"]),
    ("Kokoro", "audio", True, False, [], ["кокоро"], ["tts", "voice", "speech", "model"]),
    ("GigaAM", "audio", True, False, ["giga am"], ["гигаам"], ["asr", "russian", "speech", "model"]),
    ("FFmpeg", "audio", True, False, ["ff mpeg", "f f mpeg"], ["ффмпег"], ["audio", "video", "wav", "mp4", "decode"]),
    ("CoreAudio", "audio", True, False, ["core audio"], ["кораудио"], ["macos", "mic", "hal", "capture"]),
    ("LiveKit", "audio", True, False, ["live kit"], ["лайвкит"], ["webrtc", "voice", "audio", "agent"]),
    ("Deepgram", "audio", True, False, ["deep gram"], ["дипграм"], ["asr", "stt", "transcription", "voice", "api"]),
    ("AssemblyAI", "audio", True, False, ["assembly ai"], ["ассемблиаи"], ["asr", "transcription", "api"]),
    ("Soniox", "audio", True, False, [], ["сониокс"], ["asr", "transcription", "voice"]),
    ("Speechmatics", "audio", True, False, ["speech matics"], ["спичматикс"], ["asr", "transcription"]),
    ("WaiWai", "product", True, False, ["wai wai"], ["вайвай", "вай вай"], ["openramble", "wiseman", "company"]),
    ("Wiseman", "product", True, True, ["wise man"], ["вайзман"], ["mik", "openramble", "waiwai"]),

    # --- Developer Tools, Editors, Apple, Mobile, Platforms ---
    ("Antigravity", "dev", True, False,
     ["anti-gravity", "anti gravity"],
     ["антигравити", "анти гравити"],
     ["project", "editor", "ide", "agent", "code", "google"]),
    ("Cursor", "dev", True, True,
     [],
     ["курсор"],
     ["openramble", "editor", "ide", "code", "vscode", "composer", "tab", "agent", "claude"]),
    ("Windsurf", "dev", True, False, ["wind surf"], ["вайндсерф", "виндсерф"], ["editor", "ide", "code", "cascade"]),
    ("TestFlight", "dev", True, True,
     ["test flight", "test-flight", "test fly it"],
     ["тестфлайт", "тест флайт"],
     ["upload", "build", "builds", "beta", "ios", "iphone", "xcode", "apple", "release", "app"]),
    ("Product Hunt", "product", True, True,
     ["product hand", "product on"],
     ["продактхант", "продакт хант"],
     ["launch", "launching", "upvote", "startup", "maker", "release", "app", "beta"]),
    ("Hyperstack", "cloud", True, False,
     ["hyper stack", "hyperstat", "hyperstactonite"],
     ["гиперстак", "хайперстек"],
     ["rent", "machine", "gpu", "gpus", "server", "cloud", "cluster", "h100"]),
    ("Kamatera", "cloud", True, False, [], ["каматера"], ["server", "vps", "cloud", "machine"]),
    ("Hetzner", "cloud", True, False, [], ["хетцнер", "гетцнер"], ["server", "vps", "cloud", "dedicated"]),
    ("RunPod", "cloud", True, False, ["run pod"], ["ранпод"], ["gpu", "pod", "cloud", "inference", "training"]),
    ("Cloudflare", "cloud", True, True, ["cloud flare"], ["клаудфлер", "клаудфлейр"], ["workers", "r2", "dns", "cdn", "edge", "pages"]),
    ("Vercel", "cloud", True, False, [], ["версел"], ["deploy", "nextjs", "frontend", "preview", "edge"]),
    ("Supabase", "data", True, False, ["supa base"], ["супабейз"], ["postgres", "auth", "database", "storage", "realtime"]),
    ("GitHub", "dev", True, False, ["git hub"], ["гитхаб", "гит хаб"], ["repo", "pr", "pull", "actions", "commit", "push", "issue"]),
    ("GitLab", "dev", True, False, ["git lab"], ["гитлаб", "гит лаб"], ["repo", "ci", "merge", "pipeline"]),
    ("Xcode", "dev", True, False, ["x code", "x-code"], ["икскод", "экскод", "экс код"], ["swift", "ios", "macos", "simulator", "build", "testflight"]),
    ("SwiftUI", "dev", True, False, ["swift ui", "swift u i"], ["свифтюай", "свифт юай"], ["ios", "macos", "xcode", "view", "apple", "appkit"]),
    ("AppKit", "dev", True, False, ["app kit"], ["аппкит"], ["macos", "swiftui", "nswindow", "xcode"]),
    ("UIKit", "dev", True, False, ["ui kit"], ["юайкит"], ["ios", "swiftui", "xcode"]),
    ("CoreML", "ai", True, False, ["core ml", "core m l"], ["кормл"], ["apple", "ane", "neural", "model", "ios"]),
    ("MetalFX", "dev", True, False, ["metal fx"], ["металфх"], ["gpu", "apple", "shader", "metal"]),
    ("XCTest", "dev", True, False, ["xc test"], ["иксситест"], ["swift", "xcode", "unit", "test"]),
    ("Notarytool", "dev", True, False, ["notary tool"], ["нотаритул"], ["apple", "notarize", "dmg", "sign", "macos"]),
    ("Sparkle", "dev", True, True, [], ["спаркл"], ["macos", "update", "updater", "appcast", "dmg", "eddsa"]),
    ("Keychain", "dev", True, True, ["key chain"], ["кичейн"], ["macos", "apple", "certificate", "codesign", "secret"]),
    ("Ghostty", "dev", True, False, [], ["гости"], ["terminal", "shell", "macos", "zig"]),
    ("WezTerm", "dev", True, False, ["wez term"], ["везтерм"], ["terminal", "shell", "rust"]),
    ("iTerm2", "dev", True, False, ["i term 2", "iterm 2"], ["айтерм"], ["terminal", "macos", "shell"]),
    ("Tmux", "dev", True, False, ["t mux"], ["тмукс"], ["terminal", "pane", "session", "ssh"]),
    ("Neovim", "dev", True, False, ["neo vim"], ["неовим"], ["editor", "vim", "lua", "lsp"]),
    ("VSCode", "dev", True, False, ["vs code", "v s code"], ["вскод", "вс код"], ["editor", "ide", "extension", "cursor"]),
    ("JetBrains", "dev", True, False, ["jet brains"], ["джетбрейнс"], ["intellij", "pycharm", "webstorm", "ide"]),
    ("PyCharm", "dev", True, False, ["py charm"], ["пайчарм"], ["python", "jetbrains", "ide"]),
    ("WebStorm", "dev", True, False, ["web storm"], ["вебшторм"], ["typescript", "jetbrains", "ide"]),
    ("IntelliJ", "dev", True, False, ["intelli j"], ["интеллиджей"], ["java", "kotlin", "jetbrains", "ide"]),
    ("RustRover", "dev", True, False, ["rust rover"], ["растровер"], ["rust", "jetbrains", "ide"]),
    ("XcodeGen", "dev", True, False, ["xcode gen"], ["икскодген"], ["project", "yml", "xcode", "macos"]),
    ("SwiftPM", "dev", True, False, ["swift pm"], ["свифтпм"], ["package", "swift", "build"]),
    ("Homebrew", "dev", True, False, ["home brew"], ["хомбрю"], ["brew", "macos", "install", "formula"]),
    ("UniFFI", "dev", True, False, ["uni ffi"], ["юниффи"], ["rust", "swift", "kotlin", "bindings", "ffi"]),
    ("Tauri", "dev", True, False, [], ["таури"], ["rust", "desktop", "webview", "electron", "app"]),
    ("Electron", "dev", True, True, [], ["электрон"], ["desktop", "chromium", "node", "app", "tauri"]),
    ("Playwright", "web", True, True, ["play wright"], ["плейрайт"], ["browser", "test", "e2e", "headless", "chromium"]),
    ("Puppeteer", "web", True, True, [], ["паппетир"], ["browser", "chrome", "headless", "scrape"]),
    ("Storybook", "web", True, True, ["story book"], ["сторибук"], ["component", "ui", "react", "frontend"]),
    ("Tailwind", "web", True, True, ["tail wind"], ["тейлвинд"], ["css", "classes", "react", "nextjs", "ui"]),
    ("TailwindCSS", "web", True, False, ["tailwind css"], ["тейлвиндксс", "тейлвинд цсс"], ["css", "frontend", "ui"]),
    ("Next.js", "web", True, False, ["next js", "next j s"], ["некст", "некстджс"], ["react", "vercel", "ssr", "app", "router"]),
    ("Node.js", "web", True, False, ["node js", "node j s"], ["нода", "нодджс"], ["javascript", "npm", "runtime", "server"]),
    ("Vue.js", "web", True, False, ["vue js"], ["вью"], ["frontend", "nuxt", "component"]),
    ("Nuxt.js", "web", True, False, ["nuxt js"], ["накст"], ["vue", "ssr", "frontend"]),
    ("Three.js", "web", True, False, ["three js"], ["триджс"], ["webgl", "3d", "canvas", "shader"]),
    ("SvelteKit", "web", True, False, ["svelte kit"], ["свелткит"], ["svelte", "frontend", "ssr"]),
    ("TypeScript", "lang", True, False, ["type script"], ["тайпскрипт", "тайп-скрипт"], ["javascript", "types", "tsconfig", "npm", "react"]),
    ("JavaScript", "lang", True, False, ["java script"], ["джаваскрипт"], ["typescript", "node", "browser", "npm"]),
    ("Python", "lang", True, True, [], ["пайтон", "питон"], ["pip", "uv", "pytest", "pytorch", "fastapi", "script", "venv"]),
    ("Rust", "lang", True, True, [], ["раст"], ["cargo", "crate", "crates", "clippy", "rustc", "borrow", "tokio", "ffi"]),
    ("Swift", "lang", True, True, [], ["свифт"], ["xcode", "swiftui", "ios", "macos", "spm", "actor", "sendable"]),
    ("Kotlin", "lang", True, False, [], ["котлин"], ["android", "compose", "gradle", "jvm", "jetpack"]),
    ("Golang", "lang", True, False, ["go lang"], ["голанг"], ["go", "goroutine", "compiler", "server"]),
    ("WebAssembly", "lang", True, False, ["web assembly"], ["вебассембли"], ["wasm", "browser", "rust", "runtime"]),
    ("PyTorch", "ai", True, False, ["pie torch", "py torch"], ["пайторч"], ["tensor", "cuda", "gpu", "train", "model", "python"]),
    ("TensorFlow", "ai", True, False, ["tensor flow"], ["тензорфлоу"], ["model", "keras", "ml", "python"]),
    ("ONNX", "ai", True, False, ["on nx"], ["оннкс"], ["runtime", "model", "export", "sherpa", "inference"]),
    ("TensorRT", "ai", True, False, ["tensor rt"], ["тензоррт"], ["nvidia", "cuda", "gpu", "inference"]),
    ("Triton", "ai", True, True, [], ["тритон"], ["cuda", "kernel", "gpu", "pytorch", "inference"]),
    ("CUDA", "ai", True, False, [], ["куда"], ["nvidia", "gpu", "kernel", "pytorch", "vram"]),
    ("GGUF", "ai", True, False, ["g g u f"], ["ггуф"], ["quantized", "llama", "q4", "q8", "model", "weights"]),
    ("MLX", "ai", True, False, ["m l x"], ["млх"], ["apple", "metal", "silicon", "model", "quantized"]),
    ("FastAPI", "web", True, False, ["fast api"], ["фастапи"], ["python", "uvicorn", "pydantic", "endpoint", "server"]),
    ("Pydantic", "web", True, False, ["py dantic"], ["пайдантик"], ["python", "schema", "validation", "fastapi"]),
    ("GraphQL", "web", True, False, ["graph ql", "graph q l"], ["графкюэль"], ["schema", "query", "mutation", "apollo", "api"]),
    ("PostgreSQL", "data", True, False, ["postgres ql", "postgre sql"], ["постгрескюэль", "постгрес кю эль"], ["database", "sql", "supabase", "query", "pg"]),
    ("Postgres", "data", True, False, ["post gres"], ["постгрес"], ["database", "sql", "query", "supabase", "migration"]),
    ("SQLite", "data", True, False, ["sql lite", "sequel lite"], ["эскюлайт"], ["database", "sql", "local", "wal", "file"]),
    ("ClickHouse", "data", True, False, ["click house"], ["кликхаус"], ["analytics", "sql", "columnar", "database", "query"]),
    ("DuckDB", "data", True, False, ["duck db"], ["дакдб"], ["parquet", "sql", "analytics", "dataframe"]),
    ("Snowflake", "data", True, True, ["snow flake"], ["сноуфлейк"], ["warehouse", "sql", "data", "analytics"]),
    ("Databricks", "data", True, False, ["data bricks"], ["датабрикс"], ["spark", "lakehouse", "data", "ml"]),
    ("BigQuery", "data", True, False, ["big query"], ["бигквери"], ["google", "sql", "warehouse", "analytics"]),
    ("MongoDB", "data", True, False, ["mongo db"], ["монгодб", "монго"], ["database", "nosql", "document", "collection"]),
    ("Redis", "data", True, True, [], ["редис"], ["cache", "queue", "pubsub", "key", "upstash"]),
    ("Kafka", "data", True, True, [], ["кафка"], ["topic", "stream", "consumer", "broker", "events"]),
    ("Kubernetes", "cloud", True, False, ["k8s", "k 8 s"], ["кубернетес", "кубер"], ["pod", "cluster", "helm", "kubectl", "docker", "deploy"]),
    ("Docker", "cloud", True, True, [], ["докер"], ["container", "image", "compose", "dockerfile", "kubernetes"]),
    ("Terraform", "cloud", True, False, ["terra form"], ["терраформ"], ["infra", "iac", "aws", "plan", "apply", "cloud"]),
    ("Nginx", "cloud", True, False, ["engine x"], ["нжинкс", "энджинкс"], ["proxy", "reverse", "server", "config", "ssl"]),
    ("Datadog", "cloud", True, False, ["data dog"], ["датадог"], ["metrics", "apm", "logs", "traces", "monitoring"]),
    ("Grafana", "cloud", True, False, [], ["графана"], ["dashboard", "prometheus", "metrics", "alerts"]),
    ("Prometheus", "cloud", True, True, [], ["прометеус"], ["metrics", "grafana", "scrape", "alerts"]),
    ("OpenTelemetry", "cloud", True, False, ["open telemetry"], ["опентелеметрия"], ["traces", "spans", "metrics", "otel"]),
    ("Sentry", "dev", False, True, [], ["сентри"], ["error", "crash", "stacktrace", "issue", "dsn"]),
    ("PostHog", "product", True, False, ["post hog"], ["постхог"], ["analytics", "events", "flags", "funnel"]),
    ("Stripe", "product", True, True, [], ["страйп"], ["payment", "checkout", "webhook", "invoice", "billing", "subscription"]),
    ("Linear", "product", True, True, [], ["линейр", "линеар"], ["issue", "issues", "ticket", "sprint", "project", "roadmap"]),
    ("Notion", "product", True, True, [], ["ноушн"], ["page", "docs", "workspace", "database", "wiki"]),
    ("Figma", "product", True, False, [], ["фигма"], ["design", "frame", "component", "prototype", "ui"]),
    ("Slack", "product", True, True, [], ["слак"], ["channel", "workspace", "bot", "message", "webhook"]),
    ("Telegram", "product", True, True, [], ["телеграм", "телега"], ["bot", "channel", "chat", "message", "api"]),
    ("Discord", "product", True, True, [], ["дискорд"], ["server", "channel", "bot", "webhook"]),
    ("Raycast", "dev", True, True, ["ray cast"], ["рейкаст"], ["launcher", "macos", "extension", "shortcut"]),
    ("Obsidian", "product", True, True, [], ["обсидиан"], ["vault", "markdown", "notes", "plugin"]),
    ("1Password", "dev", True, False, ["one password", "one-password"], ["ванпасворд"], ["vault", "secret", "op", "cli", "credentials"]),
    ("AirDrop", "product", True, True, ["air drop"], ["эйрдроп"], ["mac", "iphone", "share", "apple", "file"]),
    ("MacBook", "product", True, False, ["mac book"], ["макбук"], ["apple", "macos", "m4", "pro", "laptop"]),
    ("iPhone", "product", True, False, ["i phone"], ["айфон"], ["ios", "apple", "app", "testflight", "keyboard"]),
    ("iPad", "product", True, False, ["i pad"], ["айпад"], ["ios", "apple", "swiftui"]),
    ("AirPods", "product", True, False, ["air pods"], ["эйрподс"], ["apple", "bluetooth", "mic", "audio"]),
    ("SpeechSegmenter", "dev", True, False, ["speech segmenter"], [], ["openramble", "vad", "audio", "pause"]),
    ("DictationCore", "dev", True, False, ["dictation core"], [], ["openramble", "swift", "pipeline", "package"]),
    ("RambleCore", "dev", True, False, ["ramble core"], [], ["openramble", "rust", "ffi", "core"]),
    ("Jetpack Compose", "dev", True, False, ["jetpack compose"], ["джетпак компоуз"], ["android", "kotlin", "ui"]),
    ("Android Studio", "dev", True, False, ["android studio"], ["андроид студио"], ["android", "gradle", "kotlin", "emulator"]),
    ("Bauspiel", "dev", True, False, [], [], ["openramble", "design", "ui", "tokens"]),
    ("RedMadRobot", "product", True, True, ["red mad robot"], ["редмэдробот"], ["pull", "request", "project", "app", "studio"]),
    ("YouTube", "product", True, True, ["you tube"], ["ютуб"], ["video", "channel", "upload", "captions", "stream"]),
    ("LinkedIn", "product", True, True, ["linked in"], ["линкедин"], ["profile", "post", "network", "recruiting"]),
    ("WhatsApp", "product", True, True, ["whats app"], ["ватсап", "вотсап"], ["message", "chat", "phone"]),
    ("FaceTime", "product", True, True, ["face time"], ["фейстайм"], ["apple", "call", "video", "iphone"]),
    ("PowerPoint", "product", True, True, ["power point"], ["пауэрпоинт"], ["slides", "deck", "presentation", "keynote"]),
    ("Dropbox", "product", True, True, ["drop box"], ["дропбокс"], ["sync", "folder", "files", "cloud"]),
    ("SoundCloud", "audio", True, True, ["sound cloud"], ["саундклауд"], ["audio", "track", "music", "podcast"]),
]


@dataclass
class TermEntry:
    written: str
    cluster: str
    boost: bool = False
    colliding: bool = False
    inflects_ru: bool = True
    en_spoken: set[str] = field(default_factory=set)
    ru_spoken: set[str] = field(default_factory=set)
    keywords: set[str] = field(default_factory=set)
    priority: int = 100
    source: str = ""


def fetch_bytes(url: str, timeout: int = 25) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def fetch_cmudict_words() -> set[str]:
    """Load ordinary English words from BSD-2-Clause CMUdict to guard collisions."""
    raw = fetch_bytes(SOURCES["cmudict"][0]).decode("utf-8", errors="ignore")
    words: set[str] = set()
    for line in raw.splitlines():
        if not line or line.startswith(";;;"):
            continue
        word = line.split(" ", 1)[0].strip()
        # Strip alternate pronunciation markers like "(2)"
        word = re.sub(r"\(\d+\)$", "", word).lower()
        if re.fullmatch(r"[a-z]{2,20}", word):
            words.add(word)
    return words


def load_system_dict_words() -> set[str]:
    """Optional build-time supplement from local Webster's 1934 public domain dict."""
    p = Path("/usr/share/dict/words")
    if not p.exists():
        return set()
    words: set[str] = set()
    for line in p.read_text(encoding="utf-8", errors="ignore").splitlines():
        w = line.strip()
        if w and w.islower() and re.fullmatch(r"[a-z]{2,20}", w):
            words.add(w)
    return words


def en_to_ru_translit(term: str) -> str | None:
    """Conservative phonetic EN->RU transliteration for technical single-word terms."""
    clean = term.strip()
    if not re.fullmatch(r"[A-Za-z][A-Za-z]{4,18}", clean):
        return None
    s = clean.lower()
    rules = [
        ("tion", "шн"), ("sion", "жн"), ("tch", "ч"), ("sch", "ш"),
        ("ght", "т"), ("ph", "ф"), ("sh", "ш"), ("ch", "ч"), ("th", "т"),
        ("ck", "к"), ("qu", "кв"), ("wh", "в"), ("wr", "р"), ("kn", "н"),
        ("ee", "и"), ("oo", "у"), ("ai", "ей"), ("ay", "ей"), ("ey", "ей"),
        ("ou", "ау"), ("ow", "оу"), ("au", "о"), ("aw", "о"),
        ("ce", "се"), ("ci", "си"), ("cy", "си"),
        ("ge", "дже"), ("gi", "джи"),
    ]
    single = {
        "a": "а", "b": "б", "c": "к", "d": "д", "e": "е", "f": "ф",
        "g": "г", "h": "х", "i": "и", "j": "дж", "k": "к", "l": "л",
        "m": "м", "n": "н", "o": "о", "p": "п", "q": "к", "r": "р",
        "s": "с", "t": "т", "u": "у", "v": "в", "w": "в", "x": "кс",
        "y": "и", "z": "з",
    }
    out = []
    i = 0
    while i < len(s):
        matched = False
        for pat, rep in rules:
            if s.startswith(pat, i):
                out.append(rep)
                i += len(pat)
                matched = True
                break
        if not matched:
            out.append(single.get(s[i], ""))
            i += 1
    ru = "".join(out)
    return ru if len(ru) >= 5 else None


def clean_model_name(raw: str) -> str | None:
    """Turn a raw models.dev or LiteLLM name into a clean human-speakable term."""
    name = raw.strip()
    # Skip internal routing prefixes / noisy API slugs
    if re.match(r"^(FW-|ft:|arn:|us\.|eu\.|ap\.|global\.|accounts/|projects/)", name, re.I):
        return None
    # Remove parenthetical notes, colons, trailing tags
    name = re.sub(r"\([^)]*\)", " ", name)
    name = re.sub(r":.*$", "", name)
    name = re.sub(
        r"\b(FP8|FP16|BF16|INT8|INT4|Q4_K_M|Q8_0|IT|Instruct|Preview|Experimental|Latest|Free|Beta|Alpha|Online|Exacto|Thinking|Non-Thinking|Abliterated|TTS|STT|Live|Image|Translate|Transcribe|Cyber)\b",
        " ",
        name,
        flags=re.I,
    )
    name = re.sub(r"\b20\d{6}\b", " ", name)
    name = re.sub(r"\b\d{4}-\d{2}-\d{2}\b", " ", name)
    name = re.sub(r"\b\d+(\.\d+)?[BMK]\b", " ", name, flags=re.I)
    name = re.sub(r"[_/]+", " ", name)
    name = re.sub(r"\s*-\s*-\s*", "-", name)
    name = re.sub(r"\s+", " ", name).strip(" -.")
    # Collapse dangling hyphens around spaces (e.g. "Nano- -A3B")
    name = re.sub(r"\s+-\s*", " ", name)
    name = re.sub(r"-\s+", " ", name).strip(" -.")
    if not name or len(name) < 3 or len(name) > 28:
        return None
    words = name.split()
    if len(words) > 3:
        name = " ".join(words[:2]).strip(" -.")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 .+#-]{1,26}[A-Za-z0-9+#]", name):
        return None
    if "--" in name or "  " in name:
        return None
    if not any(c.isalpha() for c in name):
        return None
    if re.fullmatch(r"[vV]?\d+(\.\d+)*", name):
        return None
    # Skip single-letter hyphen prefixes like "o-mini", "a-1"
    if re.match(r"^[a-zA-Z]-[a-z]", name) and len(name) < 6:
        return None
    return name


def add_term(
    registry: dict[str, TermEntry],
    written: str,
    cluster: str,
    *,
    boost: bool = False,
    colliding: bool = False,
    en_spoken: list[str] | None = None,
    ru_spoken: list[str] | None = None,
    keywords: list[str] | None = None,
    priority: int = 100,
    source: str = "",
) -> None:
    written = re.sub(r"\s+", " ", written).strip()
    if not written or "\t" in written or "\n" in written:
        return
    key = written.lower()
    if key in registry:
        entry = registry[key]
        if priority < entry.priority:
            entry.written = written
            entry.cluster = cluster
            entry.priority = priority
        entry.boost = entry.boost or boost
        entry.colliding = entry.colliding or colliding
        if en_spoken:
            entry.en_spoken.update(s.strip().lower() for s in en_spoken if s.strip())
        if ru_spoken:
            entry.ru_spoken.update(s.strip().lower() for s in ru_spoken if s.strip())
        if keywords:
            entry.keywords.update(k.strip().lower() for k in keywords if k.strip())
        return
    registry[key] = TermEntry(
        written=written,
        cluster=cluster,
        boost=boost,
        colliding=colliding,
        en_spoken={s.strip().lower() for s in (en_spoken or []) if s.strip()},
        ru_spoken={s.strip().lower() for s in (ru_spoken or []) if s.strip()},
        keywords={k.strip().lower() for k in (keywords or []) if k.strip()},
        priority=priority,
        source=source,
    )


def harvest_models_dev(registry: dict[str, TermEntry], ordinary_en: set[str], limit: int = 1100) -> int:
    data = json.loads(fetch_bytes(SOURCES["models_dev"][0]))
    before = len(registry)
    # First pass: all provider names (highest value)
    for prov_id, prov in sorted(data.items()):
        if not isinstance(prov, dict):
            continue
        pname = clean_model_name(str(prov.get("name") or prov_id))
        if pname and pname.lower() not in ordinary_en:
            add_term(registry, pname, "ai", priority=20, source="models.dev")
    # Second pass: clean model names & families up to `limit`
    for prov_id, prov in sorted(data.items()):
        if len(registry) - before >= limit:
            break
        if not isinstance(prov, dict):
            continue
        models = prov.get("models") or {}
        if not isinstance(models, dict):
            continue
        for mid, m in sorted(models.items()):
            if len(registry) - before >= limit:
                break
            if not isinstance(m, dict):
                continue
            for cand in (m.get("name"), m.get("family")):
                if not cand:
                    continue
                cleaned = clean_model_name(str(cand))
                if not cleaned:
                    continue
                low = cleaned.lower()
                if low in ordinary_en and " " not in low:
                    continue
                if " " in low and all(p in ordinary_en or p.isdigit() for p in low.split()):
                    continue
                if any(c.isupper() or c.isdigit() or c in "-." for c in cleaned) or low not in ordinary_en:
                    add_term(registry, cleaned, "ai", priority=30, source="models.dev")
    return len(registry) - before


def harvest_litellm(registry: dict[str, TermEntry], ordinary_en: set[str], limit: int = 450) -> int:
    data = json.loads(fetch_bytes(SOURCES["litellm"][0]))
    before = len(registry)
    seen_families: set[str] = set()
    for raw_key, meta in sorted(data.items()):
        if len(registry) - before >= limit:
            break
        if raw_key == "sample_spec" or not isinstance(meta, dict):
            continue
        provider = str(meta.get("litellm_provider") or "").strip()
        if provider and re.fullmatch(r"[a-z][a-z0-9_-]{2,22}", provider):
            pretty = provider.replace("_", " ").replace("-", " ").title()
            if pretty.lower() not in ordinary_en and not all(
                p in ordinary_en for p in pretty.lower().split()
            ):
                add_term(registry, pretty, "ai", priority=40, source="litellm")
        slug = raw_key.split("/")[-1]
        if re.match(r"^(ft:|arn:|us\.|eu\.|ap\.|global\.|FW-)", slug, re.I):
            continue
        slug = re.sub(
            r"[-:@.](20\d{6}|\d{4}-\d{2}-\d{2}|v\d+:\d+|latest|preview|instruct|fp8|bf16|tts|live|image|transcribe|translate)$",
            "",
            slug,
            flags=re.I,
        )
        cleaned = clean_model_name(slug)
        if not cleaned:
            continue
        low = cleaned.lower()
        if low in seen_families or low in ordinary_en:
            continue
        if " " in low and all(p in ordinary_en or p.isdigit() for p in low.split()):
            continue
        seen_families.add(low)
        if any(c in "-." or c.isdigit() for c in cleaned) or low not in ordinary_en:
            pretty = cleaned if any(c.isupper() for c in cleaned) else cleaned[0].upper() + cleaned[1:]
            add_term(registry, pretty, "ai", priority=45, source="litellm")
    return len(registry) - before


def harvest_npm_high_impact(registry: dict[str, TermEntry], ordinary_en: set[str], limit: int = 1400) -> int:
    js = fetch_bytes(SOURCES["npm_high_impact"][0]).decode("utf-8", errors="ignore")
    pkgs = re.findall(r"'([^']+)'", js)
    before = len(registry)
    for rank, pkg in enumerate(pkgs):
        if len(registry) - before >= limit:
            break
        if pkg.startswith("@"):
            parts = pkg[1:].split("/", 1)
            scope = parts[0]
            if re.fullmatch(r"[a-z][a-z0-9-]{3,20}", scope) and scope not in ordinary_en and "-" not in scope:
                add_term(registry, scope, "web", priority=38, source="npm-high-impact")
            continue
        if not re.fullmatch(r"[a-z][a-z0-9-]{3,24}", pkg):
            continue
        parts = pkg.split("-")
        if len(parts) == 1:
            if pkg in ordinary_en or len(pkg) < 4:
                continue
        else:
            if len(parts) > 2:
                continue
            if all(p in ordinary_en or len(p) <= 2 for p in parts):
                continue
            if parts[0] in {"is", "has", "get", "set", "to", "as", "in", "on", "of", "no", "un", "re", "de"}:
                continue
        add_term(registry, pkg, "web", priority=38 + rank // 250, source="npm-high-impact")
    return len(registry) - before


def harvest_wikidata(registry: dict[str, TermEntry], ordinary_en: set[str]) -> int:
    """Query Wikidata (CC0) for programming languages, DBMS, and notable dev software with EN + RU labels."""
    queries = [
        (
            "lang",
            """SELECT ?en ?ru WHERE {
              ?item wdt:P31 wd:Q9143 .
              ?item wikibase:sitelinks ?sl . FILTER(?sl >= 8)
              ?item rdfs:label ?en . FILTER(LANG(?en) = "en")
              OPTIONAL { ?item rdfs:label ?ru . FILTER(LANG(?ru) = "ru") }
            } ORDER BY DESC(?sl) LIMIT 450""",
        ),
        (
            "data",
            """SELECT ?en ?ru WHERE {
              ?item wdt:P31/wdt:P279? wd:Q176165 .
              ?item wikibase:sitelinks ?sl . FILTER(?sl >= 5)
              ?item rdfs:label ?en . FILTER(LANG(?en) = "en")
              OPTIONAL { ?item rdfs:label ?ru . FILTER(LANG(?ru) = "ru") }
            } ORDER BY DESC(?sl) LIMIT 350""",
        ),
        (
            "dev",
            """SELECT ?en ?ru WHERE {
              VALUES ?cls { wd:Q1330336 wd:Q188860 wd:Q341 wd:Q9135 }
              ?item wdt:P31 ?cls .
              ?item wikibase:sitelinks ?sl . FILTER(?sl >= 12)
              ?item rdfs:label ?en . FILTER(LANG(?en) = "en")
              OPTIONAL { ?item rdfs:label ?ru . FILTER(LANG(?ru) = "ru") }
            } ORDER BY DESC(?sl) LIMIT 700""",
        ),
    ]
    before = len(registry)
    for cluster, sparql in queries:
        url = SOURCES["wikidata"][0] + "?format=json&query=" + urllib.parse.quote(sparql)
        try:
            payload = json.loads(fetch_bytes(url, timeout=30))
        except Exception as exc:
            print(f"warning: wikidata query ({cluster}) skipped: {exc}", file=sys.stderr)
            continue
        for row in payload.get("results", {}).get("bindings", []):
            en = row.get("en", {}).get("value", "").strip()
            ru = row.get("ru", {}).get("value", "").strip()
            if not en or len(en) < 3 or len(en) > 28:
                continue
            if "(" in en or "," in en or "/" in en or ":" in en:
                continue
            if len(en.split()) > 2:
                continue
            if not re.fullmatch(r"[A-Za-z][A-Za-z0-9 .+#-]{1,26}[A-Za-z0-9+#]", en):
                continue
            low = en.lower()
            is_ordinary = low in ordinary_en or (
                " " in low and all(p in ordinary_en for p in low.split())
            )
            if is_ordinary and low not in registry:
                continue
            ru_list = []
            if ru and re.fullmatch(r"[А-Яа-яЁё][А-Яа-яЁё -]{3,26}", ru):
                ru_low = ru.lower()
                if ru_low not in CURATED_COMMON_WORDS:
                    ru_list.append(ru_low)
            add_term(
                registry,
                en,
                cluster,
                colliding=is_ordinary,
                ru_spoken=ru_list,
                priority=35,
                source="wikidata",
            )
    return len(registry) - before


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", type=Path, default=OUT_TSV)
    ap.add_argument("--attribution", type=Path, default=OUT_ATTR)
    ap.add_argument("--max-terms", type=int, default=3600)
    args = ap.parse_args()

    print("1/6 Loading ordinary English word collision set (CMUdict BSD-2 + system dict)...")
    cmu_words = fetch_cmudict_words()
    sys_words = load_system_dict_words()
    ordinary_en = cmu_words | sys_words | {w for w in CURATED_COMMON_WORDS if w.isascii()}
    print(f"    loaded {len(ordinary_en):,} ordinary English words for collision filtering")

    registry: dict[str, TermEntry] = {}

    print("2/6 Adding curated OpenRamble AI & developer seed...")
    for written, cluster, boost, colliding, en_sp, ru_sp, kws in CURATED_SEED:
        low = written.lower()
        is_col = colliding or (low in ordinary_en)
        add_term(
            registry,
            written,
            cluster,
            boost=boost,
            colliding=is_col,
            en_spoken=en_sp,
            ru_spoken=ru_sp,
            keywords=kws,
            priority=1,
            source="curated",
        )
    seed_count = len(registry)
    print(f"    seed terms: {seed_count}")

    print("3/6 Harvesting models.dev (MIT)...")
    n_mdev = harvest_models_dev(registry, ordinary_en)
    print(f"    added {n_mdev} terms (total {len(registry)})")

    print("4/6 Harvesting LiteLLM model catalog (MIT)...")
    n_lite = harvest_litellm(registry, ordinary_en)
    print(f"    added {n_lite} terms (total {len(registry)})")

    print("5/6 Harvesting Wikidata programming languages, DBMS, dev software (CC0)...")
    n_wd = harvest_wikidata(registry, ordinary_en)
    print(f"    added {n_wd} terms (total {len(registry)})")

    print("6/6 Harvesting npm-high-impact developer packages (MIT)...")
    n_npm = harvest_npm_high_impact(registry, ordinary_en)
    print(f"    added {n_npm} terms (total {len(registry)})")

    # Sort deterministically by priority, then written name; trim to max_terms.
    entries = sorted(registry.values(), key=lambda e: (e.priority, e.written.lower(), e.written))
    if len(entries) > args.max_terms:
        entries = entries[: args.max_terms]

    # Post-pass: generate safe Russian spoken forms for non-colliding single-word entries
    # that do not yet have a Cyrillic spoken form, and mark every colliding entry.
    ru_seen: dict[str, str] = {}
    for e in entries:
        for r in list(e.ru_spoken):
            if r in ru_seen and ru_seen[r] != e.written:
                e.ru_spoken.discard(r)
            else:
                ru_seen[r] = e.written

    # Curated terms whose colliding flag was explicitly set to False stay non-colliding
    # even if CMUdict happens to contain a rare or technical spelling (e.g. "typescript", "antigravity").
    curated_non_colliding = {
        w.lower() for w, _, _, col, _, _, _ in CURATED_SEED if not col
    }

    for e in entries:
        low = e.written.lower()
        if low in curated_non_colliding:
            e.colliding = False
        elif low in CURATED_COMMON_WORDS or (low in ordinary_en and " " not in low):
            e.colliding = True
        if not e.ru_spoken and not e.colliding:
            ru = en_to_ru_translit(e.written)
            if ru and ru not in CURATED_COMMON_WORDS and ru not in ru_seen:
                e.ru_spoken.add(ru)
                ru_seen[ru] = e.written

    # Collect the compact shipped ordinary-word collision list:
    # every curated common word/phrase + every single-word colliding form or
    # ordinary multi-word spoken variant in our curated seed.
    shipped_common: set[str] = set(CURATED_COMMON_WORDS)
    for e in entries:
        if e.colliding:
            shipped_common.add(e.written.lower())
        for cand in e.en_spoken:
            if cand in curated_non_colliding:
                continue
            if cand in ordinary_en:
                shipped_common.add(cand)
            elif " " in cand and all(p in ordinary_en or p.isdigit() for p in cand.split()):
                shipped_common.add(cand)

    # Write compact TSV
    args.out.parent.mkdir(parents=True, exist_ok=True)
    lines: list[str] = [
        "# OpenRamble built-in AI & developer term pack (EN + RU spoken forms)",
        "# Generated by scripts/build_dev_pack.py — do not hand-edit.",
        "# Permissible open sources ONLY (ZERO CC BY-SA or restricted sources):",
        "#   models.dev (MIT), LiteLLM (MIT), npm-high-impact (MIT), Wikidata (CC0-1.0),",
        "#   CMUdict collision filter (BSD-2-Clause), OpenRamble curated seed (MIT).",
        f"# Terms: {len(entries)} | Common-word guards: {len(shipped_common)}",
    ]
    for cid in sorted(CLUSTERS):
        kws = ",".join(sorted(set(CLUSTERS[cid])))
        lines.append(f"@cluster\t{cid}\t{kws}")
    # Split @common across lines of 40 entries for clean git diffs
    common_sorted = sorted(shipped_common)
    for i in range(0, len(common_sorted), 40):
        lines.append("@common\t" + ",".join(common_sorted[i : i + 40]))

    for e in entries:
        flags = ""
        if e.boost:
            flags += "B"
        if e.colliding:
            flags += "C"
        if e.inflects_ru and e.ru_spoken:
            flags += "I"
        en_col = "|".join(sorted(e.en_spoken))
        ru_col = "|".join(sorted(e.ru_spoken))
        kw_col = "|".join(sorted(e.keywords))
        lines.append(f"{e.written}\t{e.cluster}\t{flags}\t{en_col}\t{ru_col}\t{kw_col}")

    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Write attribution markdown
    src_counts: dict[str, int] = {}
    for e in entries:
        src_counts[e.source] = src_counts.get(e.source, 0) + 1
    boost_count = sum(1 for e in entries if e.boost)
    ru_count = sum(1 for e in entries if e.ru_spoken)
    col_count = sum(1 for e in entries if e.colliding)

    attr_text = f"""# Built-in AI & Developer Term Pack Attribution

`dev-pack.tsv` is generated reproducibly by `scripts/build_dev_pack.py` from
permissively licensed open data sources only (no CC BY-SA, no non-commercial,
and no scraping-restricted sources).

## Pack Summary

- Total terms: **{len(entries):,}**
- Terms with Russian Cyrillic spoken forms: **{ru_count:,}**
- Acoustic boost tier (`B` flag): **{boost_count:,}**
- Context-gated colliding terms (`C` flag): **{col_count:,}**
- Ordinary-word & phrase collision guards: **{len(shipped_common):,}**

## Sources & Licenses

| Source | License | Terms Contributed | URL |
|---|---|---:|---|
| OpenRamble curated AI & dev seed | MIT | {src_counts.get('curated', 0):,} | `scripts/build_dev_pack.py` |
| models.dev | MIT | {src_counts.get('models.dev', 0):,} | https://models.dev/api.json |
| LiteLLM model catalog | MIT | {src_counts.get('litellm', 0):,} | https://github.com/BerriAI/litellm |
| Wikidata (programming languages, DBMS, software) | CC0 1.0 | {src_counts.get('wikidata', 0):,} | https://query.wikidata.org/sparql |
| npm-high-impact | MIT | {src_counts.get('npm-high-impact', 0):,} | https://github.com/wooorm/npm-high-impact |
| CMU Pronouncing Dictionary (collision filter only) | BSD-2-Clause | filter | https://github.com/cmusphinx/cmudict |
"""
    args.attribution.write_text(attr_text, encoding="utf-8")

    size_kb = args.out.stat().st_size / 1024.0
    print(f"\nWrote {args.out} ({size_kb:.1f} KB, {len(entries)} terms, {ru_count} with RU forms, {boost_count} boost-tier)")
    print(f"Wrote {args.attribution}")
    assert len(entries) >= 3000, f"expected >= 3,000 terms, got {len(entries)}"
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
