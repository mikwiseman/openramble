//! Reads the file of a model. `convert.py` writes it, and says at its top how
//! it is laid out.

use crate::dense::{Dense, Gelu, Matrix, Norm, Scales, WIDEST};
use crate::net::{Layer, Net};
use crate::pieces::Pieces;
use crate::{Language, Tagger};

const FORMAT: &str = "crossing-out 1";

/// The bytes are not a whole model of this version.
#[derive(Debug, PartialEq, Eq)]
pub struct BadFile;

impl std::fmt::Display for BadFile {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("this is not a whole model of the kind \"crossing-out 1\"")
    }
}

impl std::error::Error for BadFile {}

pub fn read(bytes: &[u8]) -> Result<Tagger<'_>, BadFile> {
    let mut rest = Rest(bytes);
    if rest.line()? != FORMAT {
        return Err(BadFile);
    }
    let language = match rest.setting("language")? {
        "en" => Language::English,
        "ru" => Language::Russian,
        _ => return Err(BadFile),
    };
    let lower = match rest.setting("lower")? {
        "yes" => true,
        "no" => false,
        _ => return Err(BadFile),
    };
    let words = rest.size("words", 1 << 20)?;
    let positions = rest.size("positions", 1 << 16)?;
    let narrow = rest.size("narrow", WIDEST)?;
    let width = rest.size("width", WIDEST)?;
    let inner = rest.size("inner", WIDEST)?;
    let layers = rest.size("layers", 100)?;
    let heads = rest.size("heads", width)?;
    if !rest.line()?.is_empty() || positions < 3 || width % heads != 0 {
        return Err(BadFile);
    }

    let list = (0..words).map(|_| rest.line()).collect::<Result<_, _>>()?;
    let pieces = Pieces::new(list, lower).ok_or(BadFile)?;
    let net = Net {
        table: rest.matrix(words, narrow)?,
        positions,
        place: rest.matrix(positions, narrow)?,
        norm: rest.norm(narrow)?,
        widen: match narrow == width {
            true => None,
            false => Some(rest.dense(width, narrow)?),
        },
        layers: (0..layers)
            .map(|_| rest.layer(width, inner, heads))
            .collect::<Result<_, _>>()?,
        verdict: rest.dense(2, width)?,
        gelu: Gelu::new(),
    };
    match rest.0 {
        [] => Ok(Tagger {
            language,
            pieces,
            net,
        }),
        _ => Err(BadFile),
    }
}

/// What has not been read yet.
struct Rest<'a>(&'a [u8]);

impl<'a> Rest<'a> {
    fn take(&mut self, length: usize) -> Result<&'a [u8], BadFile> {
        let (taken, rest) = self.0.split_at_checked(length).ok_or(BadFile)?;
        self.0 = rest;
        Ok(taken)
    }

    fn line(&mut self) -> Result<&'a str, BadFile> {
        let length = self.0.iter().position(|&byte| byte == b'\n');
        let line = self.take(length.ok_or(BadFile)?)?;
        self.take(1)?;
        std::str::from_utf8(line).map_err(|_| BadFile)
    }

    fn setting(&mut self, name: &str) -> Result<&'a str, BadFile> {
        let (found, value) = self.line()?.split_once(' ').ok_or(BadFile)?;
        (found == name).then_some(value).ok_or(BadFile)
    }

    fn size(&mut self, name: &str, most: usize) -> Result<usize, BadFile> {
        let size = self.setting(name)?.parse().map_err(|_| BadFile)?;
        (1..=most).contains(&size).then_some(size).ok_or(BadFile)
    }

    fn floats(&mut self, count: usize) -> Result<Vec<f32>, BadFile> {
        let bytes = self.take(count * 4)?.chunks_exact(4);
        Ok(bytes
            .map(|four| f32::from_le_bytes([four[0], four[1], four[2], four[3]]))
            .collect())
    }

    fn matrix(&mut self, rows: usize, columns: usize) -> Result<Matrix<'a>, BadFile> {
        let scales = match self.take(1)? {
            b"r" => Scales::Rows(self.floats(rows)?),
            b"c" => Scales::Columns(self.floats(columns)?),
            _ => return Err(BadFile),
        };
        Ok(Matrix {
            columns,
            scales,
            cells: self.take(rows * columns)?,
        })
    }

    fn dense(&mut self, rows: usize, columns: usize) -> Result<Dense<'a>, BadFile> {
        Ok(Dense {
            weights: self.matrix(rows, columns)?,
            bias: self.floats(rows)?,
        })
    }

    fn norm(&mut self, width: usize) -> Result<Norm, BadFile> {
        Ok(Norm {
            gain: self.floats(width)?,
            bias: self.floats(width)?,
        })
    }

    fn layer(&mut self, width: usize, inner: usize, heads: usize) -> Result<Layer<'a>, BadFile> {
        Ok(Layer {
            heads,
            query: self.dense(width, width)?,
            key: self.dense(width, width)?,
            value: self.dense(width, width)?,
            mix: self.dense(width, width)?,
            mix_norm: self.norm(width)?,
            inner: self.dense(inner, width)?,
            outer: self.dense(width, inner)?,
            outer_norm: self.norm(width)?,
        })
    }
}
