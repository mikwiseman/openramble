//! Deterministic hashed character + word n-gram semantic vector embeddings.
//!
//! Zero external model weights and zero network access: every feature (word
//! unigrams, word bigrams, and boundary-wrapped character 3-grams and 4-grams)
//! is projected via signed 64-bit FNV-1a hashing into a 256-dimensional
//! L2-normalized vector. Character n-grams give natural multilingual similarity
//! across inflected forms in English, Russian, German, Hebrew, and Greek.

/// Fixed embedding dimension for hashed n-gram projections.
pub const EMBEDDING_DIM: usize = 256;

/// L2-normalized dense hashed n-gram vector.
pub type SemanticVector = [f32; EMBEDDING_DIM];

const FNV_OFFSET: u64 = 0xcbf2_9ce4_8422_2325;
const FNV_PRIME: u64 = 0x0000_0100_0000_01b3;

fn fnv1a_bytes(seed: u64, bytes: &[u8]) -> u64 {
    let mut hash = seed;
    for &b in bytes {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(FNV_PRIME);
    }
    hash
}

fn project(vec: &mut SemanticVector, namespace: u8, bytes: &[u8], weight: f32) {
    let h = fnv1a_bytes(FNV_OFFSET ^ u64::from(namespace), bytes);
    let idx = (h as usize) & (EMBEDDING_DIM - 1);
    let sign = if ((h >> 63) & 1) == 0 { 1.0 } else { -1.0 };
    vec[idx] += sign * weight;
}

/// Compute a deterministic semantic vector from normalized tokens.
pub fn embed_tokens(tokens: &[String]) -> SemanticVector {
    let mut vec = [0.0f32; EMBEDDING_DIM];
    if tokens.is_empty() {
        return vec;
    }

    let mut scratch = String::new();
    for token in tokens {
        // Word unigram
        project(&mut vec, 1, token.as_bytes(), 1.6);

        // Character 3-grams and 4-grams on boundary-marked token (`^token$`)
        let chars: Vec<char> = std::iter::once('^')
            .chain(token.chars())
            .chain(std::iter::once('$'))
            .collect();

        for n in [3usize, 4usize] {
            if chars.len() >= n {
                let weight = if n == 3 { 0.85 } else { 0.7 };
                for window in chars.windows(n) {
                    scratch.clear();
                    for &c in window {
                        scratch.push(c);
                    }
                    project(&mut vec, n as u8, scratch.as_bytes(), weight);
                }
            }
        }
    }

    // Word bigrams capture phrase structure
    for pair in tokens.windows(2) {
        scratch.clear();
        scratch.push_str(&pair[0]);
        scratch.push(' ');
        scratch.push_str(&pair[1]);
        project(&mut vec, 2, scratch.as_bytes(), 1.15);
    }

    // L2 normalize
    let norm_sq: f32 = vec.iter().map(|v| v * v).sum();
    if norm_sq > 0.0 {
        let inv_norm = 1.0 / norm_sq.sqrt();
        for v in &mut vec {
            *v *= inv_norm;
        }
    }
    vec
}

/// Cosine similarity between two L2-normalized semantic vectors, clamped to `[0.0, 1.0]`.
pub fn cosine_similarity(a: &SemanticVector, b: &SemanticVector) -> f32 {
    let dot: f32 = a.iter().zip(b.iter()).map(|(x, y)| x * y).sum();
    dot.clamp(0.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tokenize::tokenize;

    #[test]
    fn deterministic_embeddings_score_morphologically_related_phrases_higher_than_unrelated() {
        let a = embed_tokens(&tokenize("локального распознавания речи"));
        let b = embed_tokens(&tokenize("локальное распознавание речи"));
        let c = embed_tokens(&tokenize("рецепт яблочного пирога"));

        let sim_related = cosine_similarity(&a, &b);
        let sim_unrelated = cosine_similarity(&a, &c);
        assert!(
            sim_related > 0.55 && sim_related > sim_unrelated + 0.35,
            "expected related ({sim_related:.3}) >> unrelated ({sim_unrelated:.3})"
        );
    }
}
