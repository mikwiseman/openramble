//! LeadingParts.swift. Ranges are in 16 kHz samples. Times in each
//! reading are relative to the part and may include a two-second overlap.
use crate::leading_ear::{self, HeardWord, Outcome, Reason};
use std::collections::BTreeSet;
use std::ops::Range;

#[derive(Clone, Debug)]
pub struct Part {
    pub range: Range<usize>,
    pub pieces: Vec<Vec<HeardWord>>,
    pub lock: Vec<f32>,
}

pub const STEP: usize = 1_280;
pub const OVERLAP: usize = 25 * STEP;

fn middle(w: &HeardWord) -> i64 {
    ((w.start + w.end) * 8000.) as i64
}

fn shifted(words: &[HeardWord], samples: i64) -> Vec<HeardWord> {
    let t = samples as f64 / 16000.;
    words
        .iter()
        .map(|w| HeardWord {
            start: w.start + t,
            end: w.end + t,
            ..w.clone()
        })
        .collect()
}

fn join(
    one: Vec<HeardWord>,
    other: Vec<HeardWord>,
    seam: i64,
    first: &[HeardWord],
) -> Vec<HeardWord> {
    let end = seam as f64 / 16000.;
    if seam <= 0 {
        return other.into_iter().filter(|w| middle(w) >= seam).collect();
    }
    if other.first().is_none_or(|w| w.start >= end) {
        return one.into_iter().chain(other).collect();
    }
    let start = seam - OVERLAP as i64;
    let mid = seam - OVERLAP as i64 / 2;
    let original = || {
        one.iter()
            .filter(|w| middle(w) < start)
            .chain(first.iter().filter(|w| (start..seam).contains(&middle(w))))
            .chain(other.iter().filter(|w| middle(w) >= seam))
            .cloned()
            .collect()
    };
    let keys = |words: &[HeardWord], left: bool| {
        words
            .iter()
            .enumerate()
            .filter(|(_, w)| {
                if left {
                    middle(w) >= start
                } else {
                    w.start < end
                }
            })
            .map(|(i, w)| (i, leading_ear::letters(&w.text)))
            .filter(|(_, k)| !k.is_empty())
            .collect::<Vec<_>>()
    };
    let left = keys(&one, true);
    let right = keys(&other, false);
    // Pair *every* shared occurrence in order. Ambiguous repetitions
    // and reversed clocks keep Voice's words throughout the overlap.
    let outgoing = left
        .iter()
        .filter(|(_, k)| right.iter().any(|(_, v)| v == k))
        .collect::<Vec<_>>();
    let incoming = right
        .iter()
        .filter(|(_, k)| left.iter().any(|(_, v)| v == k))
        .collect::<Vec<_>>();
    if outgoing.len() != incoming.len() {
        return original();
    }
    let mut cut: Option<(usize, usize)> = None;
    for ((i, a), (j, b)) in outgoing.into_iter().zip(incoming) {
        if a != b || middle(&one[*i]).abs_diff(middle(&other[*j])) >= 4800 {
            return original();
        }
        if cut.is_none_or(|(k, _)| middle(&one[*i]).abs_diff(mid) < middle(&one[k]).abs_diff(mid)) {
            cut = Some((*i, *j));
        }
    }
    let joined: Vec<_> = if let Some((i, j)) = cut {
        one[..=i].iter().chain(&other[j + 1..]).cloned().collect()
    } else if middle(&other[0]) >= seam {
        one.iter().chain(&other).cloned().collect()
    } else {
        one.iter()
            .filter(|w| middle(w) < mid)
            .chain(other.iter().filter(|w| middle(w) >= mid))
            .cloned()
            .collect()
    };
    if joined
        .windows(2)
        .any(|w| w[0].start > w[1].start || middle(&w[0]) > middle(&w[1]))
    {
        return original();
    }
    joined
}

fn together(run: &[Part], first: &[HeardWord]) -> (Vec<Vec<HeardWord>>, Vec<f32>) {
    let begin = run[0].range.start;
    let end = run[run.len() - 1].range.end;
    let mut pieces = Vec::new();
    for part in run {
        let seam = (part.range.start - begin) as i64;
        let mut heard = part.pieces.iter().map(|p| shifted(p, seam));
        if let Some(next) = heard.next() {
            let previous = pieces.pop().unwrap_or_default();
            pieces.push(join(previous, next, seam, first));
            pieces.extend(heard);
        }
    }
    if run.len() == 1 {
        return (pieces, run[0].lock.clone());
    }
    let mut index = 0;
    let mut lock = Vec::new();
    for row in (begin..end).step_by(STEP) {
        let center = (row + STEP / 2).min(end - 1);
        while index + 1 < run.len() && center >= run[index].range.end {
            index += 1
        }
        let Part {
            range, lock: marks, ..
        } = &run[index];
        let i = ((center - range.start) / STEP).min((marks.len() / 4).saturating_sub(1)) * 4;
        lock.extend_from_slice(marks.get(i..i + 4).unwrap_or(&[0., 0., -5., 0.]));
    }
    (pieces, lock)
}

/// Missing parts are gaps. A completed blank reading has a range and
/// marks of its own, so a late answer cannot impersonate a stranger.
pub fn write(parts: &[Part], first: &[HeardWord], keeping: &BTreeSet<usize>) -> Option<Outcome> {
    if parts.is_empty()
        || parts.iter().any(|p| p.range.is_empty() || p.lock.len() < 4)
        || parts.windows(2).any(|p| p[0].range.end > p[1].range.start)
    {
        return None;
    }
    let mut words: Vec<HeardWord> = Vec::new();
    let mut previous_led = false;
    let mut append = |mut part: &[HeardWord], boundary: usize, led: bool| {
        let Some(head) = part.first() else { return };
        if previous_led != led {
            if let Some(tail) = words.last().filter(|t| {
                t.start.max(head.start) < t.end.min(head.end)
                    && middle(t).abs_diff(middle(head)) < 4800
            }) {
                let key = leading_ear::letters(&head.text);
                let repeated = boundary > 0
                    && boundary < first.len()
                    && first[boundary - 1..=boundary]
                        .iter()
                        .all(|w| leading_ear::letters(&w.text) == key);
                if !repeated && !key.is_empty() && leading_ear::letters(&tail.text) == key {
                    if led {
                        part = &part[1..]
                    } else {
                        words.pop();
                    }
                }
            }
        }
        previous_led = led;
        words.extend_from_slice(part);
    };
    let mut next = 0;
    let mut reasons = Vec::new();
    let mut pending = parts;
    while !pending.is_empty() {
        let count = 1 + pending
            .windows(2)
            .take_while(|p| p[0].range.end == p[1].range.start)
            .count();
        let begin = pending[0].range.start as i64;
        let from = next
            + first[next..]
                .iter()
                .take_while(|w| middle(w) < begin)
                .count();
        let to_end = |i: usize| {
            from + first[from..]
                .iter()
                .take_while(|w| middle(w) < pending[i - 1].range.end as i64)
                .count()
        };
        let count =
            if count > 1 && crate::leading_english::is_mixed_ru_en(&first[from..to_end(count)]) {
                1
            } else {
                count
            };
        let to = to_end(count);
        let run = &pending[..count];
        pending = &pending[count..];
        append(&first[next..from], next, false);
        next = to;
        let mine = shifted(&first[from..to], -begin);
        if !leading_ear::is_for(&mine) || crate::leading_english::is_mixed_ru_en(&mine) {
            append(&first[from..to], from, false);
            continue;
        }
        let (pieces, lock) = together(run, &mine);
        let keep = keeping.range(from..to).map(|i| i - from).collect();
        let second = leading_ear::prepared(&pieces, &mine, &keep);
        let out = leading_ear::write(&second, &mine, &lock, "", &[]);
        reasons.push(out.reason);
        if matches!(
            out.reason,
            Reason::Led | Reason::Repaired | Reason::Stranger
        ) {
            append(&shifted(&out.words, begin), from, true);
        } else {
            append(&first[from..to], from, false)
        }
    }
    append(&first[next..], next, false);
    let reason = [Reason::Led, Reason::Repaired, Reason::Stranger]
        .into_iter()
        .find(|r| reasons.contains(r))?;
    let text = words
        .iter()
        .map(|w| w.text.as_str())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    Some(Outcome {
        text,
        words,
        reason,
    })
}
