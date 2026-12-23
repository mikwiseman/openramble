//! The arithmetic of the net. Weights stay the 8-bit cells of the file. What
//! they are multiplied with is rounded to 15 bits (14 and a sign), which costs nothing that can
//! be seen, and lets the compiler do many products at once without `unsafe`.

/// A table of weights: `rows` lines of `columns` cells.
pub struct Matrix<'a> {
    pub columns: usize,
    pub scales: Scales,
    /// Signed bytes, row after row.
    pub cells: &'a [u8],
}

pub enum Scales {
    /// One for each row.
    Rows(Vec<f32>),
    /// One for each column.
    Columns(Vec<f32>),
}

/// The largest input after rounding. 127 times this, 1024 times over, still
/// fits in 32 bits.
const FULL: f32 = 16383.0;
/// The most columns for which that holds.
pub const WIDEST: usize = 1024;

impl Matrix<'_> {
    pub fn rows(&self) -> usize {
        self.cells.len() / self.columns
    }

    /// Adds one row to `sum`.
    pub fn add_row(&self, row: usize, sum: &mut [f32]) {
        let cells = &self.cells[row * self.columns..][..self.columns];
        match &self.scales {
            Scales::Rows(scales) => {
                for (sum, &cell) in sum.iter_mut().zip(cells) {
                    *sum += scales[row] * f32::from(cell as i8);
                }
            }
            Scales::Columns(scales) => {
                for ((sum, &cell), scale) in sum.iter_mut().zip(cells).zip(scales) {
                    *sum += scale * f32::from(cell as i8);
                }
            }
        }
    }
}

/// A matrix and what is added after it: y = W x + b.
pub struct Dense<'a> {
    pub weights: Matrix<'a>,
    pub bias: Vec<f32>,
}

impl Dense<'_> {
    /// `input` holds one vector after another, and so does the result.
    pub fn apply(&self, input: &[f32]) -> Vec<f32> {
        let columns = self.weights.columns;
        let rows = self.weights.rows();
        let mut whole = vec![0i16; input.len()];
        let steps: Vec<f32> = input
            .chunks_exact(columns)
            .zip(whole.chunks_exact_mut(columns))
            .map(|(vector, whole)| self.round(vector, whole))
            .collect();

        let mut output = vec![0.0; steps.len() * rows];
        let mut row = [0i16; WIDEST];
        let row = &mut row[..columns];
        for (index, cells) in self.weights.cells.chunks_exact(columns).enumerate() {
            for (wide, &cell) in row.iter_mut().zip(cells) {
                *wide = i16::from(cell as i8);
            }
            let scale = match &self.weights.scales {
                Scales::Rows(scales) => scales[index],
                Scales::Columns(_) => 1.0,
            };
            for (vector, (whole, step)) in whole.chunks_exact(columns).zip(&steps).enumerate() {
                output[vector * rows + index] =
                    dot(row, whole) as f32 * step * scale + self.bias[index];
            }
        }
        output
    }

    /// Writes the vector in whole steps and returns the size of a step.
    fn round(&self, vector: &[f32], whole: &mut [i16]) -> f32 {
        let mut scaled = [0.0; WIDEST];
        let scaled = &mut scaled[..vector.len()];
        scaled.copy_from_slice(vector);
        if let Scales::Columns(scales) = &self.weights.scales {
            for (value, scale) in scaled.iter_mut().zip(scales) {
                *value *= scale;
            }
        }
        let largest = scaled.iter().fold(0.0f32, |most, x| most.max(x.abs()));
        if largest == 0.0 {
            return 0.0;
        }
        let to_whole = FULL / largest;
        for (whole, value) in whole.iter_mut().zip(scaled) {
            *whole = (*value * to_whole).round_ties_even() as i16;
        }
        largest / FULL
    }
}

fn dot(left: &[i16], right: &[i16]) -> i32 {
    left.iter()
        .zip(right)
        .map(|(&left, &right)| i32::from(left) * i32::from(right))
        .sum()
}

/// Brings a vector to mean 0 and spread 1, then to the learned ones.
pub struct Norm {
    pub gain: Vec<f32>,
    pub bias: Vec<f32>,
}

impl Norm {
    pub fn apply(&self, vectors: &mut [f32]) {
        let width = self.gain.len();
        for vector in vectors.chunks_exact_mut(width) {
            let mean = vector.iter().sum::<f32>() / width as f32;
            let spread = vector.iter().map(|x| (x - mean).powi(2)).sum::<f32>() / width as f32;
            let to_one = 1.0 / (spread + 1e-12).sqrt();
            for ((x, gain), bias) in vector.iter_mut().zip(&self.gain).zip(&self.bias) {
                *x = (*x - mean) * to_one * gain + bias;
            }
        }
    }
}

/// The curve between the two halves of a layer: x times the share of a normal
/// distribution below x. Read from a table, with a straight line between its
/// points, which is right to two millionths.
pub struct Gelu(Vec<f32>);

impl Gelu {
    /// From here on it is x itself, and 0 on the other side.
    const EDGE: f32 = 6.0;
    const POINTS_PER_ONE: f32 = 256.0;

    pub fn new() -> Self {
        let last = (2.0 * Self::EDGE * Self::POINTS_PER_ONE) as i32;
        let point = |at| f64::from(at as f32 / Self::POINTS_PER_ONE - Self::EDGE);
        Gelu((0..=last).map(|at| exact(point(at)) as f32).collect())
    }

    pub fn apply(&self, values: &mut [f32]) {
        for x in values {
            if *x >= Self::EDGE {
                continue;
            }
            let place = (*x + Self::EDGE).max(0.0) * Self::POINTS_PER_ONE;
            let at = (place as usize).min(self.0.len() - 2);
            let (low, high) = (self.0[at], self.0[at + 1]);
            *x = low + (high - low) * (place - at as f32);
        }
    }
}

fn exact(x: f64) -> f64 {
    // The share between 0 and x, as a series in which every term has one sign.
    let mut term = x;
    let mut sum = x;
    let mut odd = 1.0;
    while term.abs() > 1e-17 {
        odd += 2.0;
        term *= x * x / odd;
        sum += term;
    }
    let density = (-x * x / 2.0).exp() / (2.0 * std::f64::consts::PI).sqrt();
    x * (0.5 + density * sum)
}

/// Turns numbers into shares of one.
pub fn softmax(values: &mut [f32]) {
    let largest = values.iter().fold(f32::MIN, |most, x| most.max(*x));
    let mut sum = 0.0;
    for x in values.iter_mut() {
        *x = (*x - largest).exp();
        sum += *x;
    }
    for x in values {
        *x /= sum;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn close(left: &[f32], right: &[f32]) -> bool {
        left.len() == right.len() && left.iter().zip(right).all(|(a, b)| (a - b).abs() < 0.1)
    }

    #[test]
    fn a_scale_for_each_row_or_each_column() {
        let cells = [1, 2, 3, 4, 5, (-6i8) as u8];
        let dense = |scales| Dense {
            weights: Matrix {
                columns: 3,
                scales,
                cells: &cells,
            },
            bias: vec![0.0, 100.0],
        };
        let input = [1.0, 0.0, -1.0, 2.0, 2.0, 2.0];
        let by_row = dense(Scales::Rows(vec![1.0, 10.0]));
        assert!(close(&by_row.apply(&input), &[-2.0, 200.0, 12.0, 160.0]));
        let by_column = dense(Scales::Columns(vec![1.0, 10.0, 100.0]));
        assert!(close(
            &by_column.apply(&input),
            &[-299.0, 704.0, 642.0, -992.0]
        ));

        let mut sum = [1.0; 3];
        by_column.weights.add_row(1, &mut sum);
        assert_eq!(sum, [5.0, 51.0, -599.0]);
    }

    #[test]
    fn the_largest_sum_fits() {
        let row = [127i16; WIDEST];
        let input = [FULL as i16; WIDEST];
        assert_eq!(dot(&row, &input), 127 * 16383 * 1024);
    }

    #[test]
    fn gelu_as_pytorch_has_it() {
        let mut values = [-9.0, -6.0, -1.0, -0.5, 0.0, 0.3333, 1.0, 2.5, 6.0, 9.0];
        Gelu::new().apply(&mut values);
        let pytorch = [
            0.0, 0.0, -0.158_655, -0.154_269, 0.0, 0.210_161, 0.841_345, 2.484_476, 6.0, 9.0,
        ];
        for (ours, theirs) in values.iter().zip(pytorch) {
            assert!((ours - theirs).abs() < 3e-6, "{ours} {theirs}");
        }
    }
}
