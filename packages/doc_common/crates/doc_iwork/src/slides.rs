//! Extract visible slide text, embedded picture references and table values. Slide order is taken from
//! the presentation tree. Notes, masters and unattached text stay private.
use super::*;
use iwa::{bytes, number, reference, repeated, Archive, Value};
use std::collections::{HashMap, HashSet};
use tables::Budget;

pub struct Presentation {
    pub size: [f64; 2],
    pub slides: Vec<Vec<Frame>>,
}
pub enum Frame {
    Text {
        rect: [f64; 4],
        title: bool,
        text: String,
    },
    Picture {
        rect: [f64; 4],
        part: String,
    },
}

fn valid_rect(r: &[f64; 4]) -> bool {
    r[2] > 0. && r[3] > 0. && r.iter().all(|x| x.is_finite() && x.abs() <= 1e6)
}

// These names are exact package keys, never URLs or filesystem paths.
fn local_part(part: &str) -> bool {
    part.len() <= 2048
        && !part.contains([':', '\\'])
        && !part.chars().any(char::is_control)
        && part.split('/').all(|s| !matches!(s, "" | "." | ".."))
}
impl Presentation {
    fn new(size: [f64; 2]) -> Result<Self> {
        if !size.iter().all(|v| (1.0..=14400.).contains(v)) {
            return Err(Error::Invalid);
        }
        Ok(Self {
            size,
            slides: vec![],
        })
    }
    fn begin(&mut self) -> Result<()> {
        if self.slides.len() >= 512 {
            return Err(Error::Limit);
        }
        self.slides.push(Vec::new());
        Ok(())
    }
    fn picture(&mut self, rect: Option<[f64; 4]>, part: &str, budget: &mut Budget) -> Result<()> {
        let Some(rect) = rect.filter(valid_rect) else {
            return Ok(());
        };
        if !local_part(part) {
            return Ok(());
        }
        budget.reserve(part.len() + 256)?;
        self.add(Frame::Picture {
            rect,
            part: part.to_owned(),
        })
    }
    fn add(&mut self, frame: Frame) -> Result<()> {
        let slide = self.slides.last_mut().ok_or(Error::Invalid)?;
        if slide.len() >= 4096 {
            return Err(Error::Limit);
        }
        slide.push(frame);
        Ok(())
    }
    fn push(
        &mut self,
        rect: Option<[f64; 4]>,
        title: bool,
        text: String,
        budget: &mut Budget,
    ) -> Result<()> {
        if text.trim().is_empty() {
            return Ok(());
        }
        budget.reserve(text.len() + 256)?;
        if text.len() > 1 << 20 {
            return Err(Error::Limit);
        }
        let [w, h] = self.size;
        let fallback = if title {
            [w * 0.06, h * 0.05, w * 0.88, h * 0.19]
        } else {
            [w * 0.06, h * 0.26, w * 0.88, h * 0.68]
        };
        let rect = rect.filter(valid_rect).unwrap_or(fallback);
        self.add(Frame::Text { rect, title, text })
    }
}
pub fn presentation(pkg: &Package) -> Result<Presentation> {
    let pres = if let Some(doc) = index(pkg, "index.apxl")? {
        xml(&doc.root)?
    } else if let Some(doc) = index(pkg, "presentation.apxl")? {
        early_xml(&doc.root)?
    } else {
        binary(&Archive::open(pkg)?)?
    };
    if pres.slides.iter().all(Vec::is_empty) {
        return Err(Error::Unsupported);
    }
    Ok(pres)
}
fn table_text(table: Table) -> Result<String> {
    let mut out = String::new();
    let mut last: Option<(u32, u32)> = None;
    for (r, c, value) in table.cells {
        if let Some((pr, pc)) = last {
            if pr == r {
                for _ in 0..(c - pc).min(32) {
                    out.push('\t')
                }
            } else {
                out.push('\n')
            }
        }
        last = Some((r, c));
        match value {
            CellValue::Text(s) => out.push_str(&s),
            CellValue::Number(n) | CellValue::DateTime(n) | CellValue::Duration(n) => {
                out.push_str(&n.to_string())
            }
            CellValue::Bool(b) => out.push_str(if b { "TRUE" } else { "FALSE" }),
        }
        if out.len() > 1 << 20 {
            return Err(Error::Limit);
        }
    }
    Ok(out)
}
fn xy(e: &Element, x: &str, y: &str) -> Option<[f64; 2]> {
    Some([attr(e, x)?.parse().ok()?, attr(e, y)?.parse().ok()?])
}
fn rect(e: &Element) -> Option<[f64; 4]> {
    let g = child(e, "geometry")?;
    let [x, y] = xy(child(g, "position")?, "x", "y")?;
    let [w, h] = xy(child(g, "size")?, "w", "h")?;
    Some([x, y, w, h])
}

fn numbers(e: &Element, name: &str) -> Option<[f64; 2]> {
    let mut values = attr(e, name)?.split_ascii_whitespace();
    let pair = [values.next()?.parse().ok()?, values.next()?.parse().ok()?];
    values.next().is_none().then_some(pair)
}

// Keynote 1 stores the title and body together as bullet runs. The master
// supplies only visibility and geometry, never the text or media.
fn early_xml(root: &Element) -> Result<Presentation> {
    if root.local() != "presentation" {
        return Err(Error::Unsupported);
    }
    let theme = child(root, "theme");
    let mut deck = Presentation::new(
        theme
            .and_then(|t| numbers(t, "slide-size"))
            .unwrap_or([800., 600.]),
    )?;
    let mut budget = Budget::default();
    let mut masters = HashMap::new();
    if let Some(list) = theme.and_then(|t| child(t, "master-slides")) {
        for m in list.elements().filter(|e| e.local() == "master-slide") {
            if let (Some(id), Some(draw)) = (attr(m, "id"), child(m, "drawables")) {
                masters.insert(id, [child(draw, "title"), child(draw, "body")]);
            }
        }
    }
    let list = child(root, "slide-list").ok_or(Error::Unsupported)?;
    for slide in list.elements().filter(|e| e.local() == "slide") {
        deck.begin()?;
        let (Some(draw), Some(bullets)) = (child(slide, "drawables"), child(slide, "bullets"))
        else {
            continue;
        };
        let master = attr(slide, "master-slide-id").and_then(|id| masters.get(id));
        for (index, kind) in ["title", "body"].into_iter().enumerate() {
            let Some(slot) = child(draw, kind) else {
                continue;
            };
            let base = master.and_then(|m| m[index]);
            let visibility = match attr(slot, "visibility") {
                Some("tracks-master") | None => base.and_then(|m| attr(m, "visibility")),
                other => other,
            };
            if !matches!(visibility, None | Some("visible")) {
                continue;
            }
            let layout = |name| numbers(slot, name).or_else(|| base.and_then(|e| numbers(e, name)));
            let geometry = layout("location")
                .zip(layout("size"))
                .map(|([x, y], [w, h])| [x, y, w, h]);
            let title = index == 0;
            let mut content = String::new();
            for b in bullets
                .elements()
                .filter(|e| e.local() == "bullet" && (attr(e, "level") == Some("0")) == title)
            {
                let start = content.len();
                for run in b.elements().filter(|e| e.local() == "content") {
                    content.push_str(&text(run)?);
                    if content.len() > 1 << 20 {
                        return Err(Error::Limit);
                    }
                }
                if content.len() > start {
                    content.push('\n')
                }
            }
            content.pop();
            deck.push(geometry, title, content, &mut budget)?;
        }
    }
    Ok(deck)
}

fn xml_picture(e: &Element) -> Option<&str> {
    if matches!(attr(e, "placeholder"), Some("true" | "1"))
        || attr(e, "inheritance") == Some("prototype")
    {
        return None;
    }
    let image = child(e, "content")
        .and_then(|c| child(c, "image-media"))
        .unwrap_or(e);
    let data = if let Some(source) = child(image, "filtered-image") {
        let rendition = child(source, "filtered").or_else(|| child(source, "unfiltered"))?;
        child(rendition, "data")?
    } else {
        child(image, "data")?
    };
    attr(data, "path")
}

fn placeholder_style(item: &Element) -> Option<&str> {
    attr(
        child(child(item, "style")?, "placeholder-style-ref")?,
        "IDREF",
    )
}

fn xml(root: &Element) -> Result<Presentation> {
    if root.local() != "presentation" {
        return Err(Error::Unsupported);
    }
    let mut deck = Presentation::new(
        child(root, "size")
            .and_then(|e| xy(e, "w", "h"))
            .unwrap_or([1024., 768.]),
    )?;
    let mut budget = Budget::default();
    let list = child(root, "slide-list").ok_or(Error::Unsupported)?;
    // A placeholder with a dummy 100 x 100 box inherits its bounds from
    // the master via a style reference. Only collect rectangles, never text.
    let mut styles = HashMap::new();
    let mut masters = HashMap::new();
    for node in root.descendants() {
        let Some(id) = attr(node, "ID") else { continue };
        match node.local() {
            "placeholder-style" => {
                if let Some(r) = child(node, "property-map")
                    .and_then(|m| child(m, "geometry"))
                    .and_then(rect)
                {
                    styles.insert(id, r);
                }
            }
            "master-slide" => {
                for slot in node
                    .elements()
                    .filter(|e| matches!(e.local(), "title-placeholder" | "body-placeholder"))
                {
                    if let Some(style) = placeholder_style(slot) {
                        masters.insert((id, slot.local()), style);
                    }
                }
            }
            _ => (),
        }
    }
    for s in list.descendants().filter(|e| e.local() == "slide") {
        let master = child(s, "master-ref").and_then(|e| attr(e, "IDREF"));
        deck.begin()?;
        let Some(page) = child(s, "page") else {
            continue;
        };
        let mut seen = HashSet::new();
        for e in page
            .descendants()
            .filter(|d| d.local() == "drawables")
            .flat_map(Element::elements)
        {
            let (shape, geometry) = match e.local() {
                "title-placeholder-ref" | "body-placeholder-ref" => {
                    let id = attr(e, "IDREF").ok_or(Error::Invalid)?;
                    if seen.len() >= 1024 {
                        return Err(Error::Limit);
                    }
                    if !seen.insert(id) {
                        continue;
                    }
                    let kind = e.local().trim_end_matches("-ref");
                    let Some(item) = s
                        .elements()
                        .find(|c| c.local() == kind && attr(c, "ID") == Some(id))
                    else {
                        continue;
                    };
                    let geometry = rect(item)
                        .filter(|r| *r != [0., 0., 100., 100.])
                        .or_else(|| styles.get(placeholder_style(item)?).copied())
                        .or_else(|| styles.get(masters.get(&(master?, kind))?).copied());
                    (item, geometry)
                }
                "shape" => (e, rect(e)),
                "media" | "image" => {
                    if let Some(path) = xml_picture(e) {
                        deck.picture(rect(e), path, &mut budget)?;
                    }
                    continue;
                }
                "tabular-info" => {
                    if let Some(model) = child(e, "tabular-model") {
                        let cells = tables::xml_table(model, "", &mut budget)?;
                        deck.push(rect(e), false, table_text(cells)?, &mut budget)?;
                    }
                    continue;
                }
                _ => continue,
            };
            let Some(body) = child(shape, "text")
                .and_then(|t| child(t, "text-storage"))
                .and_then(|t| child(t, "text-body"))
            else {
                continue;
            };
            let mut content = String::new();
            for p in body.descendants().filter(|n| n.local() == "p") {
                if !content.is_empty() {
                    content.push('\n')
                }
                content.push_str(&text(p)?);
                if content.len() > 1 << 20 {
                    return Err(Error::Limit);
                }
            }
            deck.push(
                geometry,
                shape.local() == "title-placeholder",
                content,
                &mut budget,
            )?;
        }
    }
    Ok(deck)
}

fn pair(data: &[u8]) -> Result<[f64; 2]> {
    let mut result = [0.; 2];
    for (i, item) in result.iter_mut().enumerate() {
        let Some(Value::Fixed(v)) = iwa::find(data, i as u64 + 1)? else {
            return Err(Error::Invalid);
        };
        *item = f32::from_le_bytes(v.try_into().map_err(|_| Error::Invalid)?) as f64;
    }
    Ok(result)
}
fn binary_rect(mut data: &[u8], depth: usize) -> Result<[f64; 4]> {
    for _ in 0..depth {
        data = bytes(data, 1)?
    }
    let [x, y] = pair(bytes(data, 1)?)?;
    let [w, h] = pair(bytes(data, 2)?)?;
    Ok([x, y, w, h])
}

// Data records distinguish the original filename (3) from the actual
// stored filename (4). Field 5 can refer to a library outside the package.
fn picture_names(a: &Archive) -> Result<HashMap<u64, &str>> {
    let mut names = HashMap::new();
    let Some((11006, meta)) = a.get(2)? else {
        return Ok(names);
    };
    for entry in repeated(meta, 4, 16384)? {
        let Some(id) = iwa::optional(entry, 1)? else {
            continue;
        };
        let field = match iwa::find(entry, 4)? {
            None => iwa::find(entry, 3)?,
            value => value,
        };
        let Some(Value::Bytes(name)) = field else {
            continue;
        };
        let name = iwa::string(name)?;
        if !name.contains('/') && local_part(name) && names.insert(id, name).is_some() {
            return Err(Error::Invalid);
        }
    }
    Ok(names)
}

fn binary(a: &Archive) -> Result<Presentation> {
    let pres = a.object(reference(a.object(1, 1)?, 2)?, 2)?;
    let mut deck = Presentation::new(pair(bytes(pres, 4)?)?)?;
    let mut budget = Budget::default();
    let pictures = picture_names(a)?;
    let tree = bytes(pres, 3)?;
    let mut stack = Vec::new();
    for key in [2, 1] {
        for r in repeated(tree, key, 512)?.into_iter().rev() {
            stack.push(number(r, 1)?)
        }
        if !stack.is_empty() {
            break;
        }
    }
    let mut seen = HashSet::new();
    while let Some(id) = stack.pop() {
        if !seen.insert(id) {
            return Err(Error::Invalid);
        }
        let node = a.object(id, 4)?;
        for r in repeated(node, 1, 512)?.into_iter().rev() {
            stack.push(number(r, 1)?)
        }
        if stack.len() > 512 {
            return Err(Error::Limit);
        }
        // Some older files place a hierarchy root above the first slide.
        if iwa::find(node, 2)?.is_none() && !stack.is_empty() {
            continue;
        }
        let slide = a.object(reference(node, 2)?, 5)?;
        deck.begin()?;
        for r in repeated(slide, 7, 4096)? {
            let Some((kind, item)) = a.get(number(r, 1)?)? else {
                continue;
            };
            match kind {
                7 | 2011 => {
                    let shape = if kind == 7 { bytes(item, 1)? } else { item };
                    let Some(Value::Bytes(storage)) = iwa::find(shape, 2)? else {
                        continue;
                    };
                    let Some((2001, body)) = a.get(number(storage, 1)?)? else {
                        continue;
                    };
                    let title = kind == 7 && iwa::optional(item, 2)? == Some(2);
                    deck.push(
                        binary_rect(shape, 3).ok(),
                        title,
                        iwa::storage(body)?,
                        &mut budget,
                    )?;
                }
                3005 => {
                    // Only the slide's own full-size image reference. Do
                    // not substitute thumbnails, originals or master art.
                    if let Some(Value::Bytes(data)) = iwa::find(item, 11)? {
                        if let Some(name) = pictures.get(&number(data, 1)?) {
                            let part = format!("{}Data/{name}", a.data_prefix);
                            deck.picture(binary_rect(item, 2).ok(), &part, &mut budget)?;
                        }
                    }
                }
                6000 => {
                    let table = tables::binary_table(a, item, "", &mut budget)?;
                    deck.push(
                        binary_rect(item, 2).ok(),
                        false,
                        table_text(table)?,
                        &mut budget,
                    )?;
                }
                _ => (),
            }
        }
    }
    Ok(deck)
}

#[cfg(test)]
mod tests {
    use super::*;

    // Minimal protobuf records and a single literal Snappy block, with
    // independent document, slide and metadata archives.
    fn message(id: u8, kind: u16, payload: &[u8]) -> Vec<u8> {
        let mut desc = vec![8];
        if kind >= 128 {
            desc.extend([(kind as u8) | 0x80, (kind >> 7) as u8]);
        } else {
            desc.push(kind as u8);
        }
        desc.extend([24, payload.len() as u8]);
        let mut raw = vec![4 + desc.len() as u8, 8, id, 18, desc.len() as u8];
        raw.extend(desc);
        raw.extend(payload);
        raw
    }

    fn frame(data: Vec<u8>) -> Vec<u8> {
        assert!((1..128).contains(&data.len()));
        let mut out = vec![0, 0, 0, 0, data.len() as u8];
        if data.len() <= 60 {
            out.push(4 * (data.len() as u8 - 1))
        } else {
            out.extend([240, data.len() as u8 - 1])
        }
        out.extend(data);
        out[1] = (out.len() - 4) as u8;
        out
    }

    #[test]
    fn iwa_images_follow_slide_references_and_the_stored_package_name() {
        let mut index = Package::empty();
        let mut doc = message(1, 1, &[18, 2, 8, 3]);
        // Slide tree node 4 and a 1024 x 768 slide.
        doc.extend(message(
            3,
            2,
            &[
                26, 4, 18, 2, 8, 4, 34, 10, 13, 0, 0, 128, 68, 21, 0, 0, 64, 68,
            ],
        ));
        doc.extend(message(4, 4, &[18, 2, 8, 5]));
        index.set("Index/Document.iwa", frame(doc));
        let mut slide = message(5, 5, &[58, 2, 8, 6]);
        let image = [
            10, 26, 10, 24, 10, 10, 13, 0, 0, 32, 65, 21, 0, 0, 160, 65, 18, 10, 13, 0, 0, 72, 66,
            21, 0, 0, 200, 66, 90, 2, 8, 9, 98, 2, 8, 10,
        ];
        slide.extend(message(6, 3005, &image));
        slide.extend(message(7, 3005, &image)); // unattached
        index.set("Index/Slide.iwa", frame(slide));
        let mut meta = vec![34, 16, 8, 9, 26, 5];
        meta.extend(b"a.png");
        meta.extend([34, 5]);
        meta.extend(b"b.png");
        index.set("Index/Metadata.iwa", frame(message(2, 11006, &meta)));
        let mut pkg = Package::empty();
        pkg.set("Presentation.key/Index.zip", index.save().unwrap());
        let deck = presentation(&pkg).unwrap();
        assert_eq!(deck.slides.len(), 1);
        let [Frame::Picture { rect, part }] = deck.slides[0].as_slice() else {
            panic!("expected one picture")
        };
        assert_eq!(*rect, [10., 20., 50., 100.]);
        assert_eq!(part, "Presentation.key/Data/b.png");
    }
}
