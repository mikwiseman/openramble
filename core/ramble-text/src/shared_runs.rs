//! The runs of words two texts share: the longest one, then the same again on
//! either side of it.
//!
//! Port of `SharedRuns.swift`. A take can say the same words thousands of
//! times. Laying every copy beside every other one costs the square of its
//! length, and that for each run that is found. Here the length of the longest
//! run is searched by halves, and one walk takes all runs of that length: what
//! is left between them has only shorter ones.

use std::collections::HashMap;
use std::hash::Hash;
use std::ops::Range;

/// A run: where it starts in the old list, where in the new one, how many words.
pub(crate) type Run = (usize, usize, usize);

/// Of several runs of one length the earliest in the old list comes first, and
/// for that one the earliest place in the new list. In no order.
pub(crate) fn shared_runs<W: Hash + Eq>(old: &[W], new: &[W]) -> Vec<Run> {
    let mut numbers: HashMap<&W, u64> = HashMap::new();
    let mut numbered = Vec::with_capacity(old.len() + new.len());
    for word in old.iter().chain(new) {
        let next = numbers.len() as u64 + 1;
        numbered.push(*numbers.entry(word).or_insert(next));
    }
    let new = Words::of(numbered.split_off(old.len()));
    let old = Words::of(numbered);

    let mut runs = Vec::new();
    let mut places = Places::default();
    let mut open = vec![(0..old.numbers.len(), 0..new.numbers.len(), usize::MAX)];
    while let Some((left, right, limit)) = open.pop() {
        let count = longest(&old, &new, &left, &right, limit, &mut places);
        if count == 0 {
            continue;
        }
        places.fill(&new, &right, count);
        let (mut old_start, mut new_start, mut at) = (left.start, right.start, left.start);
        while at + count <= left.end {
            let Some(found) = places.first(&old, at, &new, new_start) else {
                at += 1;
                continue;
            };
            runs.push((at, found, count));
            open.push((old_start..at, new_start..found, count - 1));
            at += count;
            (old_start, new_start) = (at, found + count);
        }
        open.push((old_start..left.end, new_start..right.end, count - 1));
    }
    runs
}

/// How many words the longest run has, at most `limit`.
fn longest(
    old: &Words,
    new: &Words,
    left: &Range<usize>,
    right: &Range<usize>,
    limit: usize,
    places: &mut Places,
) -> usize {
    let (mut least, mut most) = (0, limit.min(left.len()).min(right.len()));
    while least < most {
        let count = least + (most - least).div_ceil(2);
        places.fill(new, right, count);
        let found = (left.start..=left.end - count)
            .find_map(|at| Some((at, places.first(old, at, new, right.start)?)));
        let Some((at, start)) = found else {
            most = count - 1;
            continue;
        };
        // It may go on.
        let behind = old.numbers[at + count..left.end]
            .iter()
            .zip(&new.numbers[start + count..right.end]);
        least = count + behind.take_while(|(a, b)| a == b).count();
    }
    least
}

/// A text as numbers, one for each different word, and their sums, from which
/// the sum of any stretch follows at once.
struct Words {
    numbers: Vec<u64>,
    sums: Vec<u64>,
}

const BASE: u64 = 0x9E37_79B9_7F4A_7C15;

impl Words {
    fn of(numbers: Vec<u64>) -> Self {
        let mut sums = Vec::with_capacity(numbers.len() + 1);
        let mut sum = 0u64;
        sums.push(sum);
        for number in &numbers {
            let mixed = (number ^ (number << 29)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            sum = sum.wrapping_mul(BASE).wrapping_add(mixed ^ (mixed >> 32));
            sums.push(sum);
        }
        Self { numbers, sums }
    }
}

/// Where each stretch of `count` words of the new list begins. Two stretches
/// with one sum are nearly always the same words, and every find is compared.
#[derive(Default)]
struct Places {
    count: usize,
    power: u64,
    start: usize,
    /// The sum, and its first place: open addressing, at most half full.
    slots: Vec<(u64, u32)>,
    /// The next place with the same sum.
    next: Vec<u32>,
}

const EMPTY: u32 = u32::MAX;
const NO_MORE: u32 = u32::MAX - 1;

impl Places {
    fn fill(&mut self, new: &Words, right: &Range<usize>, count: usize) {
        let places = right.len() + 1 - count;
        self.count = count;
        self.power = (0..count).fold(1, |power: u64, _| power.wrapping_mul(BASE));
        self.start = right.start;
        self.slots.clear();
        self.slots
            .resize((places * 2).next_power_of_two(), (0, EMPTY));
        self.next.clear();
        self.next.resize(places, NO_MORE);
        for place in (0..places).rev() {
            let sum = self.sum(new, right.start + place);
            let slot = self.slot(sum);
            if self.slots[slot].1 != EMPTY {
                self.next[place] = self.slots[slot].1;
            }
            self.slots[slot] = (sum, place as u32);
        }
    }

    /// The first place from `from` on that has the words of `old` at `at`.
    /// `from` never goes back between two fills.
    fn first(&mut self, old: &Words, at: usize, new: &Words, from: usize) -> Option<usize> {
        let slot = self.slot(self.sum(old, at));
        let mut place = self.slots[slot].1;
        if place == EMPTY {
            return None;
        }
        while place != NO_MORE && self.start + (place as usize) < from {
            place = self.next[place as usize];
        }
        self.slots[slot].1 = place;
        while place != NO_MORE {
            let start = self.start + place as usize;
            if old.numbers[at..at + self.count] == new.numbers[start..start + self.count] {
                return Some(start);
            }
            place = self.next[place as usize];
        }
        None
    }

    fn sum(&self, words: &Words, at: usize) -> u64 {
        words.sums[at + self.count].wrapping_sub(words.sums[at].wrapping_mul(self.power))
    }

    fn slot(&self, sum: u64) -> usize {
        let mask = self.slots.len() - 1;
        let mut slot = (sum.wrapping_mul(BASE) >> 32) as usize & mask;
        while self.slots[slot].1 != EMPTY && self.slots[slot].0 != sum {
            slot = (slot + 1) & mask;
        }
        slot
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The search as it was when the rule of the second ear was measured:
    /// every copy of a word is laid beside every other one.
    fn measured(old: &[u32], new: &[u32]) -> Vec<Run> {
        let mut runs = Vec::new();
        let mut open = vec![(0..old.len(), 0..new.len())];
        while let Some((left, right)) = open.pop() {
            let mut best = (left.start, right.start, 0);
            let mut ending: HashMap<usize, usize> = HashMap::new();
            for index in left.clone() {
                let mut longer = HashMap::new();
                for position in right.clone().filter(|&p| new[p] == old[index]) {
                    let before = position.checked_sub(1).and_then(|p| ending.get(&p));
                    let count = before.copied().unwrap_or(0) + 1;
                    longer.insert(position, count);
                    if count > best.2 {
                        best = (index + 1 - count, position + 1 - count, count);
                    }
                }
                ending = longer;
            }
            if best.2 == 0 {
                continue;
            }
            runs.push(best);
            open.push((left.start..best.0, right.start..best.1));
            open.push((best.0 + best.2..left.end, best.1 + best.2..right.end));
        }
        runs.sort_unstable();
        runs
    }

    #[test]
    fn the_runs_are_the_ones_the_rule_was_measured_with() {
        let mut seed = 0x2545_F491_4F6C_DD1Du64;
        let mut below = |limit: u64| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            (seed >> 20) % limit
        };
        for case in 0..6_000 {
            let different = 1 + below(7);
            let period = 1 + below(9) as usize;
            let pattern: Vec<u32> = (0..period).map(|_| below(different) as u32).collect();
            let mut text = |length: usize| -> Vec<u32> {
                (0..length)
                    .map(|at| match (case % 3, below(6)) {
                        (0, _) | (1, 0) => below(different) as u32,
                        _ => pattern[at % period],
                    })
                    .collect()
            };
            let (old, new) = (text(case % 47), text((case * 7) % 43));
            let mut runs = shared_runs(&old, &new);
            runs.sort_unstable();
            assert_eq!(runs, measured(&old, &new), "{old:?} | {new:?}");
        }
    }
}
