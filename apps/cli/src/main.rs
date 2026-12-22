//! `openramble` for Linux servers: writes down what is said in sound and video
//! files with OpenRamble's own engine, on the processor.
//!
//! The macOS tool lives in `apps/macos/OpenRambleCLI` and leans on LocalASR,
//! which is Swift and Apple-only. This one does the same job on top of the
//! shared Rust core: ffmpeg decodes any input to 16 kHz mono, silence is left
//! out, the rest is cut at pauses into pieces of at most `--max-chunk`
//! seconds, and `--workers` engines recognize the pieces in parallel. Each
//! engine runs on one thread (see `pool::load`), so parallelism comes from
//! several engines rather than from threads inside one.

// No raw system calls: a socket can only be the listener in listen.rs.
#![forbid(unsafe_code)]

use std::cell::Cell;
use std::collections::HashSet;
use std::fs::File;
use std::io::{self, ErrorKind, IsTerminal, Write};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Instant;

use openramble_cli::pool::Pool;
use openramble_cli::schedule::JobError;
use openramble_cli::serve::{Config, Keys, Log, Server, DRAIN_GRACE};
use openramble_cli::{bench, decode, engines, model, output, plan, pool};
use ramble_engine::Engine;

/// Why there is nothing to do, or no result.
enum Stop {
    Help,
    /// What was typed is not a command.
    Usage(String),
    Failed(String),
}

impl From<String> for Stop {
    fn from(message: String) -> Self {
        Stop::Failed(message)
    }
}

fn usage(message: impl Into<String>) -> Stop {
    Stop::Usage(message.into())
}

struct Options {
    inputs: Vec<String>,
    model_dir: PathBuf,
    format: String,
    workers: usize,
    max_chunk: f32,
    gate: bool,
    output_dir: Option<PathBuf>,
    segments: Option<PathBuf>,
    vocabulary: Option<PathBuf>,
    check_model: bool,
}

const USAGE: &str = "\
usage: openramble [options] AUDIO...
       openramble serve --keys FILE [options]
       openramble bench speed [options]
       openramble bench two-voices --audio FILE --enroll-a FILE --enroll-b FILE

Writes down what is said in sound and video files, on this machine. The words go
to standard output or to --output-dir, everything else to standard error.

  --format text|json|srt  what to write (default text)
  --output-dir DIR        write NAME.txt, .json or .srt there for each file; needed for
                          several files. A file that exists is never overwritten, and a
                          file that cannot be read does not stop the others.
  --segments FILE         only these parts, such as the turns of a conversation, each
                          with its label: [{\"start\": 0.5, \"end\": 7, \"label\": \"Anna\"}]
  --vocabulary FILE       words and names to favour, one per line
  --no-gate               listen to silence too instead of leaving it out
  --max-chunk SECONDS     longest piece the engine is given, 5 to 120 (default 20)
  --workers N             engines side by side (default: half the cores, at most 4)
  --model-dir DIR         folder with the .gguf model (default: $OPENRAMBLE_MODEL_DIR,
                          then ~/opt/openramble-models/parakeet-ultra-gguf)
  --check-model           check that the model is a published one, whole, and loads
  -                       read the sound from standard input
  --                      only files follow, also when a name starts with a dash

serve: answers POST /v1/speech-to-text as ElevenLabs Scribe does, and GET /health
  --keys FILE             lines of `label sha256-of-the-key [seconds it waits]`; callers
                          send the key as xi-api-key
  --listen HOST:PORT      where to listen (default 127.0.0.1:8080)
  --engines N             engines side by side (default: one for each core)
  --realtime              also answer live speech on WebSocket GET /v1/realtime, as the
                          OpenAI Realtime API does
  --vocabulary, --model-dir  as above

bench: measures speed, or two voices with and without a voice profile;
       `openramble bench --help` has its options
";

fn default_model_dir() -> PathBuf {
    std::env::var("OPENRAMBLE_MODEL_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            PathBuf::from(std::env::var("HOME").unwrap_or_default())
                .join("opt/openramble-models/parakeet-ultra-gguf")
        })
}

fn cores() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(2)
}

fn parse(args: Vec<String>) -> Result<Options, Stop> {
    let mut options = Options {
        inputs: Vec::new(),
        model_dir: default_model_dir(),
        format: "text".into(),
        workers: (cores() / 2).clamp(1, 4),
        max_chunk: 20.0,
        gate: true,
        output_dir: None,
        segments: None,
        vocabulary: None,
        check_model: false,
    };
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        let mut value = || {
            args.next()
                .ok_or_else(|| usage(format!("{arg} needs a value")))
        };
        match arg.as_str() {
            "-h" | "--help" => return Err(Stop::Help),
            "--format" => {
                options.format = value()?;
                if !["text", "json", "srt"].contains(&options.format.as_str()) {
                    return Err(usage("--format must be text, json or srt"));
                }
            }
            "--workers" => {
                options.workers = count(&value()?)
                    .ok_or_else(|| usage("--workers must be a number, at least 1"))?
            }
            "--max-chunk" => {
                options.max_chunk = value()?
                    .parse()
                    .ok()
                    .filter(|seconds| (5.0..=120.0).contains(seconds))
                    .ok_or_else(|| usage("--max-chunk must be 5 to 120 seconds"))?
            }
            "--no-gate" => options.gate = false,
            "--output-dir" => options.output_dir = Some(PathBuf::from(value()?)),
            "--model-dir" => options.model_dir = PathBuf::from(value()?),
            "--segments" => options.segments = Some(PathBuf::from(value()?)),
            "--vocabulary" => options.vocabulary = Some(PathBuf::from(value()?)),
            "--check-model" => options.check_model = true,
            "--" => options.inputs.extend(args.by_ref()),
            flag if flag.starts_with('-') && flag != STDIN => {
                return Err(usage(format!("there is no option {flag}")))
            }
            _ => options.inputs.push(arg),
        }
    }
    if options.inputs.is_empty() && !options.check_model {
        return Err(usage("which file?"));
    }
    if options.inputs.len() > 1 && options.output_dir.is_none() {
        return Err(usage(
            "several files need --output-dir, so that each keeps its own words",
        ));
    }
    Ok(options)
}

fn count(text: &str) -> Option<usize> {
    text.parse().ok().filter(|number| *number > 0)
}

/// What the system said, as a person would say it.
fn plain(error: &io::Error) -> String {
    match error.kind() {
        ErrorKind::NotFound => "there is no such file".into(),
        ErrorKind::PermissionDenied => "it may not be read".into(),
        _ => {
            let whole = error.to_string();
            match whole.rfind(" (os error ") {
                Some(at) => whole[..at].to_lowercase(),
                None => whole,
            }
        }
    }
}

fn read(file: &Path) -> Result<String, String> {
    std::fs::read_to_string(file).map_err(|error| format!("{}: {}", file.display(), plain(&error)))
}

/// Spans in samples, each with its label.
type Spans = Vec<(Range<u64>, Option<String>)>;

/// Labelled spans from a `--segments` file.
fn spans(file: &Path) -> Result<Spans, String> {
    let named = |what: String| format!("{}: {what}", file.display());
    let list: Vec<serde_json::Value> =
        serde_json::from_str(&read(file)?).map_err(|e| named(format!("not a JSON list: {e}")))?;
    list.iter()
        .enumerate()
        .map(|(index, span)| {
            let wrong = |what: &str| named(format!("part {}: {what}", index + 1));
            let second = |key: &str| {
                span.get(key)
                    .and_then(|v| v.as_f64())
                    .filter(|s| *s >= 0.0)
                    .ok_or_else(|| wrong(&format!("\"{key}\" must be in seconds")))
            };
            let start = (second("start")? * decode::RATE as f64) as u64;
            let end = (second("end")? * decode::RATE as f64) as u64;
            if end <= start {
                return Err(wrong("it ends before it starts"));
            }
            let label = span
                .get("label")
                .and_then(|v| v.as_str())
                .map(|label| label.split_whitespace().collect::<Vec<_>>().join(" "))
                .filter(|label| !label.is_empty());
            Ok((start..end, label))
        })
        .collect()
}

/// The name that stands for standard input.
const STDIN: &str = "-";

/// One file to write down.
struct Job {
    /// What the person calls it.
    name: String,
    /// Nothing for standard input. Either is opened when its turn comes: a
    /// system lets a program hold only so many files at once.
    input: Option<PathBuf>,
    /// Where the words go, or nothing for standard output.
    output: Option<PathBuf>,
}

/// Every file that can be read and has a free place for its words. What cannot
/// be done is said now, not after an hour of work.
fn jobs(options: &Options) -> Result<(Vec<Job>, usize), String> {
    if let Some(folder) = &options.output_dir {
        std::fs::create_dir_all(folder)
            .map_err(|error| format!("{}: {}", folder.display(), plain(&error)))?;
    }
    let extension = match options.format.as_str() {
        "text" => "txt",
        other => other,
    };
    let mut taken = HashSet::new();
    let mut jobs = Vec::new();
    for input in &options.inputs {
        let path = Path::new(input);
        let is_stdin = input == STDIN;
        let stem = match path.file_stem() {
            Some(stem) if !is_stdin => stem.to_string_lossy().into_owned(),
            _ => "transcript".into(),
        };
        // a.mp3 and a.wav both want a.txt: the second becomes a-2.txt.
        let output = options.output_dir.as_ref().map(|folder| {
            let mut name = format!("{stem}.{extension}");
            let mut number = 2;
            while !taken.insert(name.to_lowercase()) {
                name = format!("{stem}-{number}.{extension}");
                number += 1;
            }
            folder.join(name)
        });
        let can_be_read = is_stdin || {
            match readable(path) {
                Ok(()) => true,
                Err(problem) => {
                    eprintln!("{input}: {problem}");
                    false
                }
            }
        };
        match (can_be_read, output) {
            (false, _) => {}
            (_, Some(there)) if there.exists() => {
                eprintln!(
                    "{input}: {} is there already, left as it is",
                    there.display()
                )
            }
            (true, output) => jobs.push(Job {
                name: match is_stdin {
                    true => "standard input".into(),
                    false => input.clone(),
                },
                input: (!is_stdin).then(|| path.to_path_buf()),
                output,
            }),
        }
    }
    let failed = options.inputs.len() - jobs.len();
    Ok((jobs, failed))
}

/// Whether there is a file that may be read. A pipe gives what is in it once,
/// so it is not opened to find out.
fn readable(path: &Path) -> Result<(), String> {
    let kind = std::fs::metadata(path).map_err(|error| plain(&error))?;
    if kind.is_dir() {
        return Err("it is a folder".into());
    }
    if kind.is_file() {
        File::open(path).map_err(|error| plain(&error))?;
    }
    Ok(())
}

/// Standard input, whole, in a file without a name: a decoder has to be able
/// to go back in it.
fn received() -> io::Result<File> {
    let mut file = tempfile::tempfile()?;
    io::copy(&mut io::stdin().lock(), &mut file)?;
    Ok(file)
}

fn transcribe(
    pool: &Pool,
    job: &Job,
    spans: Option<&Spans>,
    options: &Options,
    model: &str,
) -> Result<String, String> {
    let started = Instant::now();
    let watched = io::stderr().is_terminal();
    let name = &job.name;
    if watched {
        eprint!("{name}: reading the sound\r");
    }
    let file = match &job.input {
        Some(path) => File::open(path),
        None => received(),
    }
    .map_err(|error| plain(&error))?;
    let decoded = decode::decode(file, &std::env::temp_dir(), f64::INFINITY, &|| false)
        .map_err(|error| error.to_string())?;
    let whole = vec![(0..decoded.samples, None)];
    let (ranges, labels): (Vec<_>, Vec<_>) = spans.unwrap_or(&whole).iter().cloned().unzip();
    let pieces = plan::pieces_of_spans(
        &decoded.envelope,
        decoded.samples,
        &ranges,
        options.max_chunk,
        options.gate,
    );
    let rate = decode::RATE as f64;
    let duration = decoded.samples as f64 / rate;
    let voiced = pieces.iter().map(|(r, _)| r.end - r.start).sum::<u64>() as f64 / rate;
    if pieces.is_empty() {
        eprintln!("{name}: {duration:.0} s of sound, and nobody speaks in it");
    } else {
        eprintln!("{name}: {duration:.0} s of sound, {voiced:.0} s of speech");
    }
    // A long file takes as long as half of its length: a person who watches
    // sees how far it is.
    let told = Cell::new(0);
    let tell = || {
        let left = pool.health().queued_seconds / voiced.max(1.0);
        let done = ((1.0 - left).clamp(0.0, 1.0) * 100.0) as u32;
        if watched && told.replace(done) != done {
            eprint!("\r{done}%");
        }
        false
    };
    let id = pool.open().map_err(|refusal| format!("{refusal:?}"))?;
    let outcome = pool
        .admit(
            id,
            Arc::new(decoded.pcm),
            pieces.iter().map(|(range, _)| range.clone()).collect(),
            0.0,
            f64::INFINITY,
        )
        .map_err(|refusal| format!("{refusal:?}"))
        .and_then(|_| match pool.wait(id, &tell) {
            Some(Ok(recognized)) => Ok(recognized),
            Some(Err(JobError::Engine(problem))) => Err(problem),
            Some(Err(JobError::ShuttingDown)) | None => Err("stopped".into()),
        });
    pool.close(id);
    if told.get() > 0 {
        eprint!("\r    \r");
    }
    let segments = output::segments(&pieces, &labels, &outcome?);
    Ok(match options.format.as_str() {
        "json" => {
            let elapsed = started.elapsed().as_secs_f64();
            let value = output::json(model, duration, elapsed, &segments);
            serde_json::to_string_pretty(&value).expect("JSON values serialize") + "\n"
        }
        "srt" => output::srt(&segments, duration),
        _ => output::text(&segments),
    })
}

/// The words of one file, where they belong, and never over another file.
fn keep(text: &str, output: Option<&Path>) -> Result<(), String> {
    let Some(path) = output else {
        return io::stdout()
            .write_all(text.as_bytes())
            .map_err(|error| plain(&error));
    };
    let named = |error: io::Error| match error.kind() {
        ErrorKind::AlreadyExists => format!("{} is there already, left as it is", path.display()),
        _ => format!("{} was not written: {}", path.display(), plain(&error)),
    };
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(named)?;
    file.write_all(text.as_bytes()).map_err(|error| {
        // Half of the words are not a transcript.
        let _ = std::fs::remove_file(path);
        named(error)
    })
}

/// Words and names to favour, one per line.
fn read_vocabulary(file: &Path) -> Result<Vec<String>, String> {
    Ok(read(file)?
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_string)
        .collect())
}

/// The model file in `folder`.
fn model_in(folder: &Path) -> Result<PathBuf, String> {
    ramble_engine::model_file(folder).ok_or_else(|| {
        format!(
            "there is no .gguf model in {}. Put one there, or name its folder with --model-dir",
            folder.display()
        )
    })
}

fn run(options: Options) -> Result<(), Stop> {
    let model_file = model_in(&options.model_dir)?;
    if options.check_model {
        println!("model: {}", model_file.display());
        println!("verified: {}", model::verify(&model_file)?);
        let engine = Engine::load(&options.model_dir).map_err(|e| e.to_string())?;
        println!("backend: {:?}", engine.report());
        engine.shutdown();
        if options.inputs.is_empty() {
            return Ok(());
        }
    }
    let vocab = match &options.vocabulary {
        Some(path) => read_vocabulary(path)?,
        None => Vec::new(),
    };
    let spans = options.segments.as_deref().map(spans).transpose()?;
    let (jobs, mut failed) = jobs(&options)?;
    if !jobs.is_empty() {
        // released once every engine below is dropped
        let _engines_lock = engines::share(Path::new(engines::LOCK))?;
        let engines = pool::load(&options.model_dir, options.workers)?;
        if !vocab.is_empty() {
            for engine in &engines {
                engine.set_vocabulary(&vocab).map_err(|e| e.to_string())?;
            }
        }
        let pool = Pool::start(
            engines
                .into_iter()
                .map(|engine| Box::new(engine) as Box<dyn pool::Recognize>)
                .collect(),
        );
        let model = model::stem(&model_file);
        for job in jobs {
            let started = Instant::now();
            let done = transcribe(&pool, &job, spans.as_ref(), &options, &model)
                .and_then(|text| keep(&text, job.output.as_deref()));
            match (done, &job.output) {
                (Err(problem), _) => {
                    failed += 1;
                    eprintln!("{}: {problem}", job.name);
                }
                (Ok(()), Some(path)) => eprintln!(
                    "{}: wrote {} in {:.0} s",
                    job.name,
                    path.display(),
                    started.elapsed().as_secs_f32()
                ),
                (Ok(()), None) => eprintln!(
                    "{}: done in {:.0} s",
                    job.name,
                    started.elapsed().as_secs_f32()
                ),
            }
        }
        // every model must be dropped before the process exits, error or not
        pool.stop();
    }
    match (failed, options.inputs.len()) {
        (0, _) => Ok(()),
        (_, 1) => Err(Stop::Failed("nothing was written down".into())),
        (_, all) => Err(Stop::Failed(format!("{failed} of {all} files failed"))),
    }
}

/// `openramble serve`: load and warm the engines, listen, and on SIGTERM or
/// SIGINT drain before dropping every model and exiting 0.
fn serve(args: Vec<String>) -> Result<(), Stop> {
    let mut listen = "127.0.0.1:8080".to_string();
    let mut model_dir = default_model_dir();
    let mut engines = cores();
    let mut keys_file = None;
    let mut vocab_file = None;
    let mut realtime = false;
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        let mut value = || {
            args.next()
                .ok_or_else(|| usage(format!("{arg} needs a value")))
        };
        match arg.as_str() {
            "-h" | "--help" => return Err(Stop::Help),
            "--listen" => listen = value()?,
            "--model-dir" => model_dir = PathBuf::from(value()?),
            "--engines" => {
                engines = count(&value()?)
                    .ok_or_else(|| usage("--engines must be a number, at least 1"))?
            }
            "--keys" => keys_file = Some(PathBuf::from(value()?)),
            "--vocabulary" => vocab_file = Some(PathBuf::from(value()?)),
            "--realtime" => realtime = true,
            other => return Err(usage(format!("serve does not take {other}"))),
        }
    }
    let keys_file = keys_file.ok_or_else(|| usage("serve needs --keys FILE"))?;
    let vocab = match &vocab_file {
        Some(path) => read_vocabulary(path)?,
        None => Vec::new(),
    };
    let keys = read(&keys_file).and_then(|text| Keys::parse(&text))?;
    let model_file = model_in(&model_dir)?;
    let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
    for signal in [signal_hook::consts::SIGTERM, signal_hook::consts::SIGINT] {
        signal_hook::flag::register(signal, stop.clone()).map_err(|e| e.to_string())?;
    }
    let log: Log = Arc::new(|line: &str| eprintln!("{line}"));
    let model = model::stem(&model_file);
    log(&format!(
        "openramble serve: loading {}; callers get 429 until that is done",
        if engines == 1 {
            "1 engine".to_string()
        } else {
            format!("{engines} engines")
        }
    ));
    let mut device = String::new();
    let mut engines_lock = None;
    let server = Server::start(
        Config {
            listen,
            keys,
            temp: std::env::temp_dir(),
            model: model.clone(),
            realtime,
            log: log.clone(),
        },
        || {
            engines_lock = engines::own(
                Path::new(engines::LOCK),
                &|| stop.load(std::sync::atomic::Ordering::SeqCst),
                &|line| log(line),
            )?;
            let loaded = pool::load(&model_dir, engines)?;
            if !vocab.is_empty() {
                for engine in &loaded {
                    engine.set_vocabulary(&vocab).map_err(|e| e.to_string())?;
                }
            }
            device = loaded
                .first()
                .map(|engine| engine.report().kernels.clone())
                .unwrap_or_default();
            Ok(loaded
                .into_iter()
                .map(|engine| Box::new(engine) as Box<dyn pool::Recognize>)
                .collect())
        },
    )?;
    log(&format!(
        "openramble serve: {engines} engines on {device} kernels, model {model}, listening on {}",
        server.address()
    ));
    while !stop.load(std::sync::atomic::Ordering::SeqCst) {
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
    log("stopping: new jobs get 429; jobs in flight have up to 25 minutes");
    server.stop(DRAIN_GRACE);
    drop(engines_lock);
    log("stopped");
    Ok(())
}

fn main() -> ExitCode {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("bench") {
        args.remove(0);
        return match bench::run(&args) {
            Ok(()) => ExitCode::SUCCESS,
            Err(message) => {
                eprintln!(
                    "openramble bench: {message}\nRun openramble bench --help to see its options."
                );
                ExitCode::FAILURE
            }
        };
    }
    let outcome = if args.first().map(String::as_str) == Some("serve") {
        args.remove(0);
        serve(args)
    } else {
        parse(args).and_then(run)
    };
    match outcome {
        Ok(()) => ExitCode::SUCCESS,
        Err(Stop::Help) => {
            print!("{USAGE}");
            ExitCode::SUCCESS
        }
        Err(Stop::Usage(message)) => {
            eprintln!("openramble: {message}\nRun openramble --help to see what it can do.");
            ExitCode::FAILURE
        }
        Err(Stop::Failed(message)) => {
            eprintln!("openramble: {message}");
            ExitCode::FAILURE
        }
    }
}
