//! The net: a reader of whole texts (BERT, or ELECTRA, which is built the same)
//! with one more step at the end that says "stays" or "goes" for a piece.

use crate::dense::{softmax, Dense, Gelu, Matrix, Norm};

pub struct Net<'a> {
    pub table: Matrix<'a>,
    /// How many pieces fit at once.
    pub positions: usize,
    pub place: Matrix<'a>,
    pub norm: Norm,
    /// From the width of the table to the width of the layers, where they differ.
    pub widen: Option<Dense<'a>>,
    pub layers: Vec<Layer<'a>>,
    pub verdict: Dense<'a>,
    pub gelu: Gelu,
}

pub struct Layer<'a> {
    pub heads: usize,
    pub query: Dense<'a>,
    pub key: Dense<'a>,
    pub value: Dense<'a>,
    pub mix: Dense<'a>,
    pub mix_norm: Norm,
    pub inner: Dense<'a>,
    pub outer: Dense<'a>,
    pub outer_norm: Norm,
}

impl Net<'_> {
    /// How surely the pieces at `places` go. `ids` are the pieces of the text.
    pub fn chances(&self, ids: &[u32], places: &[usize]) -> Vec<f32> {
        let mut state = vec![0.0; ids.len() * self.table.columns];
        for (place, (&id, sum)) in ids
            .iter()
            .zip(state.chunks_exact_mut(self.table.columns))
            .enumerate()
        {
            self.table.add_row(id as usize, sum);
            self.place.add_row(place, sum);
        }
        self.norm.apply(&mut state);
        if let Some(widen) = &self.widen {
            state = widen.apply(&state);
        }
        for layer in &self.layers {
            layer.apply(&mut state, &self.gelu);
        }

        let width = self.verdict.weights.columns;
        let asked: Vec<f32> = places
            .iter()
            .flat_map(|place| &state[place * width..][..width])
            .copied()
            .collect();
        self.verdict
            .apply(&asked)
            .chunks_exact(2)
            .map(|pair| 1.0 / (1.0 + (pair[0] - pair[1]).exp()))
            .collect()
    }
}

impl Layer<'_> {
    fn apply(&self, state: &mut [f32], gelu: &Gelu) {
        add(state, &self.mix.apply(&self.attend(state)));
        self.mix_norm.apply(state);
        let mut inner = self.inner.apply(state);
        gelu.apply(&mut inner);
        add(state, &self.outer.apply(&inner));
        self.outer_norm.apply(state);
    }

    /// Every piece looks at every other one and takes from it what it needs,
    /// each head for itself.
    fn attend(&self, state: &[f32]) -> Vec<f32> {
        let width = self.query.weights.columns;
        let head = width / self.heads;
        let query = self.query.apply(state);
        let key = self.key.apply(state);
        let value = self.value.apply(state);
        let to_one = 1.0 / (head as f32).sqrt();

        let mut taken = vec![0.0; state.len()];
        let mut shares = vec![0.0; state.len() / width];
        for (query, taken) in query.chunks_exact(width).zip(taken.chunks_exact_mut(width)) {
            for from in (0..width).step_by(head) {
                let part = from..from + head;
                for (share, key) in shares.iter_mut().zip(key.chunks_exact(width)) {
                    *share = dot(&query[part.clone()], &key[part.clone()]) * to_one;
                }
                softmax(&mut shares);
                for (share, value) in shares.iter().zip(value.chunks_exact(width)) {
                    for (taken, value) in taken[part.clone()].iter_mut().zip(&value[part.clone()]) {
                        *taken += share * value;
                    }
                }
            }
        }
        taken
    }
}

fn add(state: &mut [f32], more: &[f32]) {
    for (state, more) in state.iter_mut().zip(more) {
        *state += more;
    }
}

/// Eight sums side by side, so that the compiler may do them at once.
fn dot(left: &[f32], right: &[f32]) -> f32 {
    let mut sums = [0.0; 8];
    let (left, right) = (left.chunks_exact(8), right.chunks_exact(8));
    let rest = left.remainder().iter().zip(right.remainder());
    let rest: f32 = rest.map(|(left, right)| left * right).sum();
    for (left, right) in left.zip(right) {
        for (sum, (left, right)) in sums.iter_mut().zip(left.iter().zip(right)) {
            *sum += left * right;
        }
    }
    sums.iter().sum::<f32>() + rest
}
