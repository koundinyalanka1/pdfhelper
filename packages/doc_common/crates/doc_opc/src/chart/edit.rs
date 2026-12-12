//! Make a small XML edit to a chart, leaving workbook links, cached
//! values, axis settings, series order and unrecognized extensions alone.
use super::{child, plot_kind, Chart, SERIES};
use doc_xml::{ns, Document, Element, Node};

fn named(parent: &Element, name: &str) -> Element {
    let prefix = parent.prefix();
    Element::new(
        if prefix.is_empty() {
            name.to_string()
        } else {
            format!("{prefix}:{name}")
        },
        parent.ns,
    )
}

fn drawing(name: &str, strict: bool) -> Element {
    let mut node = Element::new(format!("dh:{name}"), ns::A);
    node.set_attr(
        "xmlns:dh",
        ns::XMLNS,
        if strict {
            "http://purl.oclc.org/ooxml/drawingml/main"
        } else {
            "http://schemas.openxmlformats.org/drawingml/2006/main"
        },
    );
    node
}

fn find_mut<'a>(parent: &'a mut Element, name: &str) -> Option<&'a mut Element> {
    parent.elements_mut().find(|e| e.local() == name)
}

pub(super) fn can_edit_title(chart: &Element) -> bool {
    let Some(title) = child(chart, "title") else {
        return true;
    };
    let Some(tx) = child(title, "tx") else {
        return true;
    };
    let Some(rich) = child(tx, "rich") else {
        return false;
    };
    // A field or paragraph break can have its own meaning. Never flatten it.
    rich.elements().filter(|e| e.local() == "p").count() == 1
        && !rich
            .descendants()
            .any(|e| matches!(e.local(), "fld" | "br"))
        && rich.descendants().any(|e| e.local() == "t")
}

fn set_title(chart: &mut Element, text: &str, strict: bool) -> Result<(), &'static str> {
    if text.chars().count() > 128
        || text
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{fffe}' | '\u{ffff}'))
    {
        return Err("Use one line of up to 128 characters for the chart title.");
    }
    if !can_edit_title(chart) {
        return Err("The title uses a link, field or multiple paragraphs.");
    }
    if child(chart, "title").is_none() {
        let title = named(chart, "title");
        chart.children.insert(0, Node::Element(title));
    }
    let title = find_mut(chart, "title").ok_or("The chart has no title.")?;
    if let Some(tx) = find_mut(title, "tx") {
        let rich = find_mut(tx, "rich").ok_or("This chart title is linked.")?;
        let para = find_mut(rich, "p").ok_or("Missing chart title paragraph.")?;
        let mut first = true;
        for run in para.elements_mut().filter(|e| e.local() == "r") {
            if let Some(t) = find_mut(run, "t") {
                t.set_text(if first { text } else { "" });
                first = false;
            }
        }
        if first {
            return Err("The chart title cannot be changed.");
        }
    } else {
        let mut tx = named(title, "tx");
        let mut rich = named(title, "rich");
        rich.push(drawing("bodyPr", strict));
        rich.push(drawing("lstStyle", strict));
        let mut p = drawing("p", strict);
        let mut r = drawing("r", strict);
        let mut t = drawing("t", strict);
        t.set_text(text);
        r.push(t);
        p.push(r);
        rich.push(p);
        tx.push(rich);
        title.children.insert(0, Node::Element(tx));
    }
    if let Some(flag) = find_mut(chart, "autoTitleDeleted") {
        flag.set_attr("val", ns::NONE, "0");
    }
    Ok(())
}

pub(super) fn can_edit_name(ser: &Element) -> bool {
    let Some(tx) = child(ser, "tx") else {
        return true;
    };
    tx.elements().count() == 1
        && child(tx, "v")
            .is_some_and(|v| v.elements().next().is_none() && v.text().chars().count() <= 96)
}

fn set_name(ser: &mut Element, name: &str) -> Result<(), &'static str> {
    if name.trim().is_empty()
        || name.chars().count() > 96
        || name
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{fffe}' | '\u{ffff}'))
    {
        return Err("Use one line of 1 to 96 characters for a series name.");
    }
    if !can_edit_name(ser) {
        return Err("This series uses a linked or complex name.");
    }
    if let Some(tx) = find_mut(ser, "tx") {
        find_mut(tx, "v").ok_or("Missing name.")?.set_text(name);
    } else {
        let mut tx = named(ser, "tx");
        let mut value = named(ser, "v");
        value.set_text(name);
        tx.push(value);
        let pos = ser
            .children
            .iter()
            .position(|n| {
                n.as_element()
                    .is_some_and(|e| !matches!(e.local(), "idx" | "order"))
            })
            .unwrap_or(ser.children.len());
        ser.children.insert(pos, Node::Element(tx));
    }
    Ok(())
}

fn set_color(ser: &mut Element, kind: &str, rgb: u32, strict: bool) -> Result<(), &'static str> {
    if rgb > 0xffffff || matches!(kind, "pie" | "doughnut" | "scatter") {
        return Err("This chart uses individual point colours.");
    }
    if child(ser, "spPr").is_none() {
        let pos = ser
            .children
            .iter()
            .position(|n| {
                n.as_element()
                    .is_some_and(|e| !matches!(e.local(), "idx" | "order" | "tx"))
            })
            .unwrap_or(ser.children.len());
        let shape = named(ser, "spPr");
        ser.children.insert(pos, Node::Element(shape));
    }
    let shape = find_mut(ser, "spPr").ok_or("Missing series style.")?;
    let parent = if kind == "line" {
        if child(shape, "ln").is_none() {
            let pos = shape
                .children
                .iter()
                .position(|n| {
                    n.as_element().is_some_and(|e| {
                        matches!(
                            e.local(),
                            "effectLst" | "effectDag" | "scene3d" | "sp3d" | "extLst"
                        )
                    })
                })
                .unwrap_or(shape.children.len());
            shape
                .children
                .insert(pos, Node::Element(drawing("ln", strict)));
        }
        find_mut(shape, "ln").ok_or("Missing series line.")?
    } else {
        shape
    };
    if parent
        .elements()
        .any(|e| matches!(e.local(), "gradFill" | "blipFill" | "pattFill" | "grpFill"))
    {
        return Err("This series has a special fill. Its style was left unchanged.");
    }
    let mut fill = drawing("solidFill", strict);
    let mut color = drawing("srgbClr", strict);
    color.set_attr("val", ns::NONE, format!("{rgb:06X}"));
    fill.push(color);
    let replace = parent.children.iter().position(|n| {
        n.as_element()
            .is_some_and(|e| matches!(e.local(), "noFill" | "solidFill"))
    });
    if let Some(pos) = replace {
        parent.children[pos] = Node::Element(fill);
    } else {
        let pos = parent
            .children
            .iter()
            .position(|n| {
                n.as_element()
                    .is_some_and(|e| !matches!(e.local(), "xfrm" | "prstGeom" | "custGeom"))
            })
            .unwrap_or(parent.children.len());
        parent.children.insert(pos, Node::Element(fill));
    }
    Ok(())
}

/// On error the caller discards the private copy, so changes are atomic.
pub fn edit_chart(
    doc: &mut Document,
    part: &str,
    title: Option<&str>,
    colors: &[(usize, u32)],
    names: &[(usize, String)],
) -> Result<Chart, &'static str> {
    if colors.len() > SERIES
        || names.len() > SERIES
        || (title.is_none() && colors.is_empty() && names.is_empty())
    {
        return Err("Invalid chart changes.");
    }
    let original = Chart::parse(&doc.root, part).ok_or("Unsupported chart.")?;
    let strict = doc
        .root
        .attrs
        .iter()
        .any(|a| a.value == "http://purl.oclc.org/ooxml/drawingml/chart");
    let chart = find_mut(&mut doc.root, "chart").ok_or("Missing chart.")?;
    if let Some(text) = title {
        if !original.editable_title {
            return Err("The chart title is linked or has complex formatting.");
        }
        set_title(chart, text, strict)?;
    }
    let area = find_mut(chart, "plotArea").ok_or("Missing plot area.")?;
    fn series_at(area: &mut Element, index: usize) -> Option<&mut Element> {
        area.elements_mut()
            .filter(|p| plot_kind(p).is_some())
            .flat_map(|p| p.elements_mut().filter(|e| e.local() == "ser"))
            .nth(index)
    }
    for (index, name) in names {
        if *index >= original.series.len() {
            return Err("Unknown chart series.");
        }
        set_name(
            series_at(area, *index).ok_or("Missing chart series.")?,
            name,
        )?;
    }
    for &(index, rgb) in colors {
        let kind = original
            .series
            .get(index)
            .ok_or("Unknown chart series.")?
            .kind;
        let ser = series_at(area, index).ok_or("Missing chart series.")?;
        set_color(ser, kind, rgb, strict)?;
    }
    Chart::parse(&doc.root, part).ok_or("Invalid chart.")
}
