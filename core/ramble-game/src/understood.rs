//! Which words of a page Ramble understood.

use std::collections::HashMap;

/// Sentinel for a concatenated word pair that never appears anywhere else.
const NO_ID: u32 = u32::MAX;

// Pack (changes, u32::MAX - understood) into one u64 so `<` picks fewer
// changes first and more understood words on a tie.
const ZERO: u64 = u32::MAX as u64;
const CHANGE: u64 = 1u64 << 32;

/// For every word of `text` whether it stands in `written`. `alike` holds
/// spellings that count as the same word, such as ("steven", "stephen"). One of
/// the two may be two words, such as ("two hundred", "200"), but not three.
pub fn understood(text: &str, written: &str, alike: &[(&str, &str)]) -> Vec<bool> {
    let raw_words: Vec<&str> = text.split_whitespace().collect();
    if raw_words.is_empty() {
        return Vec::new();
    }

    let mut text_norm: Vec<String> = Vec::with_capacity(raw_words.len());
    let mut raw_to_word: Vec<Option<usize>> = Vec::with_capacity(raw_words.len());
    for raw in &raw_words {
        let norm = normalize(raw);
        if norm.is_empty() {
            raw_to_word.push(None);
        } else {
            raw_to_word.push(Some(text_norm.len()));
            text_norm.push(norm);
        }
    }

    let written_norm: Vec<String> = written
        .split_whitespace()
        .map(normalize)
        .filter(|w| !w.is_empty())
        .collect();

    if text_norm.is_empty() || written_norm.is_empty() {
        return vec![false; raw_words.len()];
    }

    let matched = align(&text_norm, &written_norm, alike);
    map_back(&raw_to_word, &matched)
}

/// Lower case, "ё" as "е", letters and digits only.
fn normalize(word: &str) -> String {
    let mut out = String::with_capacity(word.len());
    for ch in word.chars() {
        for lower in ch.to_lowercase() {
            if lower == 'ё' {
                out.push('е');
            } else if lower.is_alphanumeric() {
                out.push(lower);
            }
        }
    }
    out
}

/// Maps normalized words to compact IDs so the DP compares integers, not strings.
struct Lexicon {
    ids: HashMap<String, u32>,
    /// Words with ID < alike_adj.len() appear in `alike`; each list holds its direct peers.
    alike_adj: Vec<Vec<u32>>,
}

impl Lexicon {
    fn from_alike(alike: &[(&str, &str)]) -> Self {
        let mut ids: HashMap<String, u32> = HashMap::new();
        let mut alike_adj: Vec<Vec<u32>> = Vec::new();

        for &(left, right) in alike {
            let a = normalize(left);
            let b = normalize(right);
            if a.is_empty() || b.is_empty() || a == b {
                continue;
            }
            let ia = intern_alike(&mut ids, &mut alike_adj, a);
            let ib = intern_alike(&mut ids, &mut alike_adj, b);
            if !alike_adj[ia as usize].contains(&ib) {
                alike_adj[ia as usize].push(ib);
            }
            if !alike_adj[ib as usize].contains(&ia) {
                alike_adj[ib as usize].push(ia);
            }
        }

        Self { ids, alike_adj }
    }

    fn intern(&mut self, word: &str) -> u32 {
        if let Some(&id) = self.ids.get(word) {
            return id;
        }
        let id = self.ids.len() as u32;
        self.ids.insert(word.to_owned(), id);
        id
    }

    fn lookup(&self, word: &str) -> u32 {
        self.ids.get(word).copied().unwrap_or(NO_ID)
    }

    fn peers(&self, id: u32) -> &[u32] {
        self.alike_adj
            .get(id as usize)
            .map(Vec::as_slice)
            .unwrap_or(&[])
    }
}

fn intern_alike(
    ids: &mut HashMap<String, u32>,
    alike_adj: &mut Vec<Vec<u32>>,
    word: String,
) -> u32 {
    if let Some(&id) = ids.get(&word) {
        return id;
    }
    let id = alike_adj.len() as u32;
    ids.insert(word, id);
    alike_adj.push(Vec::new());
    id
}

#[inline]
fn matches_id(id: u32, peers: &[u32], other: u32) -> bool {
    other == id || (!peers.is_empty() && peers.contains(&other))
}

/// Line `text` and `written` up with the fewest changes, then the most
/// understood words, then the earliest understood words in `text`.
fn align(text: &[String], written: &[String], alike: &[(&str, &str)]) -> Vec<bool> {
    let mut lex = Lexicon::from_alike(alike);
    let t_id: Vec<u32> = text.iter().map(|w| lex.intern(w)).collect();
    let w_id: Vec<u32> = written.iter().map(|w| lex.intern(w)).collect();

    // Precompute IDs of adjacent pairs once so 1-to-2 and 2-to-1 checks never allocate in the DP.
    let mut scratch = String::new();
    let t2_id: Vec<u32> = text
        .windows(2)
        .map(|pair| {
            scratch.clear();
            scratch.push_str(&pair[0]);
            scratch.push_str(&pair[1]);
            lex.lookup(&scratch)
        })
        .collect();
    let w2_id: Vec<u32> = written
        .windows(2)
        .map(|pair| {
            scratch.clear();
            scratch.push_str(&pair[0]);
            scratch.push_str(&pair[1]);
            lex.lookup(&scratch)
        })
        .collect();

    let m = t_id.len();
    let n = w_id.len();
    let cols = n + 1;
    let mut best = vec![0u64; (m + 1) * cols];

    // Backward DP: best[i, j] is the best score for aligning text[i..] with written[j..].
    best[m * cols + n] = ZERO;
    for j in (0..n).rev() {
        best[m * cols + j] = best[m * cols + j + 1] + CHANGE;
    }
    for i in (0..m).rev() {
        best[i * cols + n] = best[(i + 1) * cols + n] + CHANGE;
    }

    let w_ids: &[u32] = &w_id;
    let w2_ids: &[u32] = &w2_id;
    let has_w2 = w2_ids.iter().any(|&id| id != NO_ID);

    for i in (0..m).rev() {
        let row_start = i * cols;
        let ti = t_id[i];
        let ti_peers = lex.peers(ti);
        let t2i = if i + 2 <= m { t2_id[i] } else { NO_ID };
        let t2_peers = lex.peers(t2i);
        let check_t2 = t2i != NO_ID;

        let (cur_slice, after) = best[row_start..].split_at_mut(cols);
        let next_slice: &[u64] = &after[..cols];
        let next2_slice: &[u64] = if check_t2 {
            &after[cols..2 * cols]
        } else {
            &[]
        };

        let mut right = cur_slice[n];
        let mut diag = next_slice[n];
        let mut diag2 = 0u64;

        for j in (0..n).rev() {
            let wj = w_ids[j];
            let down = next_slice[j];

            let mut cell = if wj == ti || (!ti_peers.is_empty() && ti_peers.contains(&wj)) {
                diag - 1
            } else {
                diag + CHANGE
            };

            let del = down + CHANGE;
            if del < cell {
                cell = del;
            }
            let ins = right + CHANGE;
            if ins < cell {
                cell = ins;
            }

            // One page word written as two.
            if has_w2 && j + 1 < n {
                let w2j = w2_ids[j];
                if w2j != NO_ID && (w2j == ti || (!ti_peers.is_empty() && ti_peers.contains(&w2j)))
                {
                    let split = diag2 - 1;
                    if split < cell {
                        cell = split;
                    }
                }
            }

            // Two page words written as one.
            if check_t2 && (wj == t2i || (!t2_peers.is_empty() && t2_peers.contains(&wj))) {
                let merge = next2_slice[j + 1] - 2;
                if merge < cell {
                    cell = merge;
                }
            }

            cur_slice[j] = cell;
            right = cell;
            diag2 = diag;
            diag = down;
        }
    }

    // Walk all optimal paths forward as a frontier so every tie picks the earliest true word.
    let best_slice: &[u64] = &best;
    let mut matched = vec![false; m];
    let mut cur = vec![false; cols];
    let mut pending2 = vec![false; cols];
    let mut next_cur = vec![false; cols];
    let mut next_pending2 = vec![false; cols];
    cur[0] = true;

    for i in 0..m {
        let row_start = i * cols;
        let cur_row = &best_slice[row_start..row_start + cols];
        let next_row = &best_slice[row_start + cols..row_start + 2 * cols];
        let ti = t_id[i];
        let ti_peers = lex.peers(ti);
        let t2i = if i + 2 <= m { t2_id[i] } else { NO_ID };
        let t2_peers = lex.peers(t2i);
        let check_t2 = t2i != NO_ID;
        let next2_row: &[u64] = if check_t2 {
            &best_slice[row_start + 2 * cols..row_start + 3 * cols]
        } else {
            &[]
        };

        let cur_s: &mut [bool] = &mut cur;
        // Follow optimal insertions at the same text position first.
        for j in 0..n {
            if cur_s[j] && cur_row[j + 1] + CHANGE == cur_row[j] {
                cur_s[j + 1] = true;
            }
        }

        let mut can_match = pending2.iter().any(|&active| active);
        if !can_match {
            for j in 0..n {
                if !cur_s[j] {
                    continue;
                }
                let target = cur_row[j];
                let wj = w_ids[j];
                if matches_id(ti, ti_peers, wj) && next_row[j + 1] - 1 == target {
                    can_match = true;
                    break;
                }
                if has_w2 && j + 1 < n {
                    let w2j = w2_ids[j];
                    if w2j != NO_ID
                        && matches_id(ti, ti_peers, w2j)
                        && next_row[j + 2] - 1 == target
                    {
                        can_match = true;
                        break;
                    }
                }
                if check_t2 && matches_id(t2i, t2_peers, wj) && next2_row[j + 1] - 2 == target {
                    can_match = true;
                    break;
                }
            }
        }

        matched[i] = can_match;
        next_cur.fill(false);
        next_pending2.fill(false);

        let next_cur_s: &mut [bool] = &mut next_cur;
        let next_p2_s: &mut [bool] = &mut next_pending2;

        if can_match {
            // Paths that took a 2-to-1 match at i - 1 finish their second word here.
            next_cur_s.copy_from_slice(&pending2);
            for j in 0..n {
                if !cur_s[j] {
                    continue;
                }
                let target = cur_row[j];
                let wj = w_ids[j];
                if matches_id(ti, ti_peers, wj) && next_row[j + 1] - 1 == target {
                    next_cur_s[j + 1] = true;
                }
                if has_w2 && j + 1 < n {
                    let w2j = w2_ids[j];
                    if w2j != NO_ID
                        && matches_id(ti, ti_peers, w2j)
                        && next_row[j + 2] - 1 == target
                    {
                        next_cur_s[j + 2] = true;
                    }
                }
                if check_t2 && matches_id(t2i, t2_peers, wj) && next2_row[j + 1] - 2 == target {
                    next_p2_s[j + 1] = true;
                }
            }
        } else {
            for j in 0..=n {
                if !cur_s[j] {
                    continue;
                }
                let target = cur_row[j];
                if next_row[j] + CHANGE == target {
                    next_cur_s[j] = true;
                }
                if j < n
                    && !matches_id(ti, ti_peers, w_ids[j])
                    && next_row[j + 1] + CHANGE == target
                {
                    next_cur_s[j + 1] = true;
                }
            }
        }

        std::mem::swap(&mut cur, &mut next_cur);
        std::mem::swap(&mut pending2, &mut next_pending2);
    }

    matched
}

/// Put aligned results back onto the raw space-separated parts, marking
/// punctuation-only parts as understood when both neighbouring words are.
fn map_back(raw_to_word: &[Option<usize>], matched: &[bool]) -> Vec<bool> {
    let mut result = vec![false; raw_to_word.len()];
    let mut prev_real: Option<usize> = None;

    for (slot, &word_idx) in result.iter_mut().zip(raw_to_word) {
        if let Some(w) = word_idx {
            *slot = matched[w];
            prev_real = Some(w);
        } else if let Some(left) = prev_real {
            if left + 1 < matched.len() && matched[left] && matched[left + 1] {
                *slot = true;
            }
        }
    }

    result
}
