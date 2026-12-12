//! Read bounded Snappy frames and the protobuf wire types used in IWA.
use super::*;
use std::collections::HashMap;
fn invalid() -> Error {
    Error::Invalid
}
fn large() -> Error {
    Error::Limit
}
fn unsupported() -> Error {
    Error::Unsupported
}
fn take<'a>(data: &mut &'a [u8], n: usize) -> Result<&'a [u8]> {
    let (head, tail) = data.split_at_checked(n).ok_or(Error::Invalid)?;
    *data = tail;
    Ok(head)
}
fn long(b: &[u8], at: usize) -> Result<usize> {
    Ok(u32::from_le_bytes(
        *b.get(at..)
            .and_then(|v| v.first_chunk())
            .ok_or(Error::Invalid)?,
    ) as usize)
}
fn short(b: &[u8], at: usize) -> Result<usize> {
    Ok(u16::from_le_bytes(
        *b.get(at..)
            .and_then(|v| v.first_chunk())
            .ok_or(Error::Invalid)?,
    ) as usize)
}
fn varint(data: &mut &[u8]) -> Result<u64> {
    let mut value = 0;
    for shift in (0..=63).step_by(7) {
        let b = take(data, 1)?[0];
        if shift == 63 && b > 1 {
            return Err(invalid());
        }
        value |= u64::from(b & 127) << shift;
        if b < 128 {
            return Ok(value);
        }
    }
    Err(invalid())
}
fn length(data: &mut &[u8]) -> Result<usize> {
    usize::try_from(varint(data)?).map_err(|_| large())
}

// IWA frames prefix each raw Snappy block with a type byte and a
// three-byte little-endian compressed length. Back references are local to
// one block and may overlap the bytes being produced.
fn expand(mut data: &[u8], max: usize) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    let mut frames = 0;
    while !data.is_empty() {
        frames += 1;
        if frames > 4096 {
            return Err(large());
        }
        let header = long(take(&mut data, 4)?, 0)?;
        if header & 255 != 0 {
            return Err(unsupported());
        }
        let mut block = take(&mut data, header >> 8)?;
        let expected = length(&mut block)?;
        let start = out.len();
        if expected > max - start {
            return Err(large());
        }
        let end = start + expected;
        while !block.is_empty() {
            let tag = take(&mut block, 1)?[0] as usize;
            let size = tag >> 2;
            let (n, offset) = match tag & 3 {
                0 => {
                    let len = if size < 60 {
                        size
                    } else {
                        let mut buf = [0; 4];
                        buf[..size - 59].copy_from_slice(take(&mut block, size - 59)?);
                        u32::from_le_bytes(buf) as usize
                    };
                    let n = len.checked_add(1).ok_or_else(large)?;
                    if n > end - out.len() {
                        return Err(invalid());
                    }
                    out.extend_from_slice(take(&mut block, n)?);
                    continue;
                }
                1 => (
                    4 + (size & 7),
                    ((tag & 224) << 3) + take(&mut block, 1)?[0] as usize,
                ),
                2 => (1 + size, short(take(&mut block, 2)?, 0)?),
                _ => (1 + size, long(take(&mut block, 4)?, 0)?),
            };
            if n > end - out.len() || offset == 0 || offset > out.len() - start {
                return Err(invalid());
            }
            for _ in 0..n {
                out.push(out[out.len() - offset])
            }
        }
        if out.len() != end {
            return Err(invalid());
        }
    }
    Ok(out)
}

pub(crate) enum Value<'a> {
    Integer(u64),
    Bytes(&'a [u8]),
    Fixed(&'a [u8]),
}
pub(crate) fn field<'a>(data: &mut &'a [u8]) -> Result<(u64, Value<'a>)> {
    let key = varint(data)?;
    if key >> 3 == 0 {
        return Err(invalid());
    }
    let value = match key & 7 {
        0 => Value::Integer(varint(data)?),
        2 => {
            let n = length(data)?;
            Value::Bytes(take(data, n)?)
        }
        1 | 5 => Value::Fixed(take(data, if key & 7 == 1 { 8 } else { 4 })?),
        _ => return Err(invalid()),
    };
    Ok((key >> 3, value))
}

pub(crate) fn number(mut data: &[u8], key: u64) -> Result<u64> {
    while !data.is_empty() {
        if let (k, Value::Integer(n)) = field(&mut data)? {
            if k == key {
                return Ok(n);
            }
        }
    }
    Err(invalid())
}

pub(crate) fn find(mut data: &[u8], key: u64) -> Result<Option<Value<'_>>> {
    let mut result = None;
    while !data.is_empty() {
        let (k, v) = field(&mut data)?;
        if k == key && result.replace(v).is_some() {
            return Err(Error::Invalid);
        }
    }
    Ok(result)
}
pub(crate) fn bytes(data: &[u8], key: u64) -> Result<&[u8]> {
    match find(data, key)? {
        Some(Value::Bytes(v)) => Ok(v),
        _ => Err(Error::Invalid),
    }
}
pub(crate) fn optional(data: &[u8], key: u64) -> Result<Option<u64>> {
    match find(data, key)? {
        Some(Value::Integer(v)) => Ok(Some(v)),
        None => Ok(None),
        _ => Err(Error::Invalid),
    }
}
pub(crate) fn reference(data: &[u8], key: u64) -> Result<u64> {
    number(bytes(data, key)?, 1)
}
pub(crate) fn repeated(mut data: &[u8], key: u64, max: usize) -> Result<Vec<&[u8]>> {
    let mut out = Vec::new();
    while !data.is_empty() {
        let (k, v) = field(&mut data)?;
        if k == key {
            let Value::Bytes(b) = v else {
                return Err(Error::Invalid);
            };
            if out.len() >= max {
                return Err(Error::Limit);
            }
            out.push(b)
        }
    }
    Ok(out)
}
pub(crate) fn string(data: &[u8]) -> Result<&str> {
    std::str::from_utf8(data).map_err(|_| Error::Invalid)
}
pub(crate) fn storage(data: &[u8]) -> Result<String> {
    let mut out = String::new();
    for b in repeated(data, 3, 60000)? {
        if b.len() > MAX_TEXT - out.len() {
            return Err(Error::Limit);
        }
        for c in string(b)?.chars() {
            match c {
                '\u{5}' | '\u{b}' | '\u{c}' => out.push('\n'),
                '\r' | '\n' | '\t' => out.push(c),
                '\u{fffc}' => (),
                c if !c.is_control() => out.push(c),
                _ => (),
            }
        }
    }
    Ok(out)
}

#[derive(Default)]
pub(crate) struct Archive {
    objects: HashMap<u64, (u64, Vec<u8>)>,
    // Image data lives next to Index.zip even when the index is nested.
    pub(crate) data_prefix: String,
    decoded: usize,
    messages: usize,
    // Limit repeated reads of shared objects as well as the stored size.
    visited: std::cell::Cell<usize>,
}
impl Archive {
    pub fn open(pkg: &Package) -> Result<Self> {
        let outer = pkg.part_names();
        let mut nested = outer.iter().filter(|n| {
            n.as_str() == "Index.zip"
                || n.ends_with(".key/Index.zip")
                || n.ends_with(".numbers/Index.zip")
        });
        let inner;
        let mut a = Self::default();
        let pkg = if let Some(name) = nested.next() {
            a.data_prefix = name.trim_end_matches("Index.zip").to_string();
            if nested.next().is_some() || pkg.exists("Index/Document.iwa") {
                return Err(Error::Invalid);
            }
            inner = Package::open_with_limits(
                pkg.read(name).map_err(|_| Error::Invalid)?,
                doc_opc::PackageLimits {
                    max_part: MAX_PART as u64,
                    max_total: 96 << 20,
                    ..Default::default()
                },
            )
            .map_err(|_| Error::Invalid)?;
            &inner
        } else {
            pkg
        };
        if !pkg.duplicate_parts().is_empty() {
            return Err(Error::Invalid);
        }
        if pkg.exists(".iwph") || !(pkg.exists("Index/Document.iwa") || pkg.exists("Document.iwa"))
        {
            return Err(Error::Unsupported);
        }
        for name in pkg.part_names() {
            let short = name.strip_prefix("Index/").unwrap_or(&name);
            if short.ends_with(".iwa")
                && (matches!(short, "Document.iwa" | "CalculationEngine.iwa")
                    || short.starts_with("CalculationEngine-")
                    || short.starts_with("Slide")
                    || short.starts_with("Tables/"))
            {
                let data = pkg.read(&name).map_err(|_| Error::Invalid)?;
                a.add(&data)?;
            }
        }
        if matches!(a.objects.get(&1), Some((1, _)))
            && a.objects.values().any(|(kind, _)| *kind == 3005)
        {
            if let Some(name) = ["Index/Metadata.iwa", "Metadata.iwa"]
                .into_iter()
                .find(|n| pkg.exists(n))
            {
                let data = pkg.read(name).map_err(|_| Error::Invalid)?;
                a.add_part(&data, true)?;
            }
        }
        Ok(a)
    }
    pub fn add(&mut self, bytes: &[u8]) -> Result<()> {
        self.add_part(bytes, false)
    }
    fn add_part(&mut self, bytes: &[u8], metadata: bool) -> Result<()> {
        let plain = expand(bytes, MAX_PART.min((64 << 20) - self.decoded))?;
        self.decoded += plain.len();
        let mut data = plain.as_slice();
        while !data.is_empty() {
            let size = length(&mut data)?;
            let mut header = take(&mut data, size)?;
            let id = number(header, 1)?;
            while !header.is_empty() {
                let (2, Value::Bytes(desc)) = field(&mut header)? else {
                    continue;
                };
                self.messages += 1;
                if self.messages > 100000 {
                    return Err(Error::Limit);
                }
                let kind = number(desc, 1)?;
                let size = usize::try_from(number(desc, 3)?).map_err(|_| Error::Limit)?;
                let content = take(&mut data, size)?;
                let keep = if metadata {
                    kind == 11006 && id == 2
                } else {
                    matches!(
                        kind,
                        1 | 2
                            | 4
                            | 5
                            | 7
                            | 2001
                            | 2011
                            | 3005
                            | 6000
                            | 6001
                            | 6002
                            | 6005
                            | 6218
                            | 10000
                    )
                };
                if keep && self.objects.insert(id, (kind, content.to_vec())).is_some() {
                    return Err(Error::Invalid);
                }
            }
        }
        Ok(())
    }
    pub fn get(&self, id: u64) -> Result<Option<(u64, &[u8])>> {
        let Some((t, b)) = self.objects.get(&id) else {
            return Ok(None);
        };
        let n = self.visited.get() + b.len() + 64;
        if n > 128 << 20 {
            return Err(Error::Limit);
        }
        self.visited.set(n);
        Ok(Some((*t, b)))
    }
    pub fn object(&self, id: u64, kind: u64) -> Result<&[u8]> {
        match self.get(id)? {
            Some((t, b)) if t == kind => Ok(b),
            _ => Err(Error::Unsupported),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snappy_frames_are_bounded_and_do_not_share_history() {
        // Three literal bytes followed by a six-byte overlapping copy.
        let frame = [0, 8, 0, 0, 9, 8, b'a', b'b', b'c', 22, 3, 0];
        assert_eq!(expand(&frame, 9).unwrap(), b"abcabcabc");
        assert_eq!(expand(&frame, 8), Err(Error::Limit));
        for i in 1..frame.len() {
            assert!(expand(&frame[..i], 64).is_err());
        }
        let mut joined = frame.to_vec();
        joined.extend([0, 4, 0, 0, 6, 22, 3, 0]);
        assert_eq!(expand(&joined, 64), Err(Error::Invalid));
        let mut bad = frame;
        bad[10] = 0;
        assert_eq!(expand(&bad, 9), Err(Error::Invalid));
    }

    #[test]
    fn references_reject_wrong_types_and_duplicate_singular_fields() {
        assert!(reference(&[8, 3], 1).is_err());
        assert!(reference(&[10, 2, 8, 3, 10, 2, 8, 4], 1).is_err());
        assert!(repeated(&[10, 1, 1, 10, 1, 2], 1, 1).is_err());
        assert!(field(&mut &[0x80; 12][..]).is_err());
        assert!(field(&mut &[10, 10, 0][..]).is_err());
        assert_eq!(storage(b"\x1a\x02Hi\x1a\x02!\x05").unwrap(), "Hi!\n");
    }

    #[test]
    fn reject_bad_archive_lengths_and_repeated_objects() {
        let object = [0, 11, 0, 0, 9, 32, 8, 8, 1, 18, 4, 8, 2, 24, 0];
        let mut archive = Archive::default();
        archive.add(&object).unwrap();
        assert_eq!(archive.object(1, 2).unwrap(), b"");
        assert_eq!(archive.add(&object), Err(Error::Invalid));
        for i in 1..object.len() {
            assert!(Archive::default().add(&object[..i]).is_err());
        }
    }
}
