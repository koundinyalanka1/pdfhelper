"""Canonical DocHelper AI tool schemas shared across dataset generation,
fine-tuning, evaluation, and mirrored 1-to-1 by lib/ai/doc_tools.dart.
"""

from __future__ import annotations

SYSTEM_PROMPT = (
    "You are DocHelper AI, a helpful multilingual on-device office assistant. "
    "You can chat naturally in the user's language, summarize and answer questions "
    "about documents (PDF, Word, Excel, PowerPoint, Text, Markdown, JSON, Archives), "
    "edit and create files using the DocHelper Rust engine tools, and search the web "
    "when web search tools are available.\n"
    "Rules:\n"
    "- Always reply in the same language the user used unless asked otherwise.\n"
    "- Never invent file paths or document contents. If you need a path, call list_files "
    "first; if you need contents, call read_document or search_document first.\n"
    "- Before editing a specific Word paragraph or slide shape, read the document first "
    "to get its exact id.\n"
    "- Report tool results clearly, including the saved file path and any warnings."
)

DOC_TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "list_files",
            "description": (
                "List documents stored in the user's DocHelper library. Use this "
                "when the user refers to a file by partial name or asks what files exist."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "Optional case-insensitive filename filter.",
                    },
                    "kind": {
                        "type": "string",
                        "enum": ["pdf", "word", "sheet", "slides", "text", "archive"],
                        "description": "Optional document kind filter.",
                    },
                    "limit": {
                        "type": "integer",
                        "description": "Maximum number of files to return (default 20).",
                    },
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "read_document",
            "description": (
                "Read text, metadata, and structure from any supported document "
                "(PDF, Word, Excel/CSV/ODS, PowerPoint/ODP, Text/Markdown/JSON, or ZIP/TAR) "
                "using DocHelper's native Rust engines. Returns paragraph IDs for Word, "
                "A1 cell values for spreadsheets, slide/shape IDs for presentations, and "
                "page text for PDFs."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {
                        "type": "string",
                        "description": "Absolute path to the document.",
                    },
                    "max_chars": {
                        "type": "integer",
                        "description": "Maximum characters to return (default 6000).",
                    },
                    "page_range": {
                        "type": "string",
                        "description": "Optional 1-based page/slide range, e.g. '1-3' or '2'.",
                    },
                    "sheet_name": {
                        "type": "string",
                        "description": "Optional worksheet name for spreadsheets.",
                    },
                },
                "required": ["path"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "search_document",
            "description": (
                "Search for text inside a PDF, Word, spreadsheet, presentation, or text "
                "document using DocHelper's Rust engines and return matching locations."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {
                        "type": "string",
                        "description": "Absolute path to the document.",
                    },
                    "query": {
                        "type": "string",
                        "description": "Text to search for.",
                    },
                    "match_case": {
                        "type": "boolean",
                        "description": "Whether search is case-sensitive (default false).",
                    },
                },
                "required": ["path", "query"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "word_edit",
            "description": (
                "Edit, create, or export Word/ODT documents (.docx, .odt, .rtf, .doc, .wps) "
                "in place using the Rust word engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "replace_all",
                            "set_paragraph",
                            "append_paragraph",
                            "delete_block",
                            "insert_table",
                            "create",
                            "export_pdf",
                        ],
                        "description": "Operation to perform on the Word document.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to an existing document (required except for create).",
                    },
                    "find": {
                        "type": "string",
                        "description": "Text to find (for replace_all).",
                    },
                    "replace": {
                        "type": "string",
                        "description": "Replacement text (for replace_all).",
                    },
                    "match_case": {
                        "type": "boolean",
                        "description": "Case-sensitive replacement (default false).",
                    },
                    "para_id": {
                        "type": "integer",
                        "description": "Paragraph or block ID (for set_paragraph, delete_block, insert_table).",
                    },
                    "text": {
                        "type": "string",
                        "description": "Paragraph text (for set_paragraph or append_paragraph).",
                    },
                    "style": {
                        "type": "string",
                        "description": "Optional paragraph style ID such as 'Heading1', 'Heading2', or 'Normal'.",
                    },
                    "rows": {
                        "type": "integer",
                        "description": "Table row count (for insert_table).",
                    },
                    "cols": {
                        "type": "integer",
                        "description": "Table column count (for insert_table).",
                    },
                    "paragraphs": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Paragraph strings for a new document (for create).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Output filename without extension (for create or export_pdf).",
                    },
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "sheet_edit",
            "description": (
                "Edit, create, recalculate, or export spreadsheets (.xlsx, .ods, .csv, .xls, .et) "
                "using the Rust spreadsheet engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "set_cells",
                            "insert_rows",
                            "delete_rows",
                            "insert_cols",
                            "delete_cols",
                            "add_sheet",
                            "rename_sheet",
                            "create",
                            "export_pdf",
                        ],
                        "description": "Operation to perform on the spreadsheet.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to an existing spreadsheet (required except for create).",
                    },
                    "sheet_index": {
                        "type": "integer",
                        "description": "0-based worksheet index (default 0).",
                    },
                    "cells": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "ref": {
                                    "type": "string",
                                    "description": "A1 cell reference like 'A1' or 'C5'.",
                                },
                                "value": {
                                    "type": "string",
                                    "description": "Cell text, number, date, or formula starting with '='.",
                                },
                            },
                            "required": ["ref", "value"],
                        },
                        "description": "Cells to set (for set_cells or create).",
                    },
                    "at": {
                        "type": "integer",
                        "description": "0-based row or column index (for insert/delete rows/cols).",
                    },
                    "count": {
                        "type": "integer",
                        "description": "Number of rows or columns to insert/delete (default 1).",
                    },
                    "name": {
                        "type": "string",
                        "description": "Sheet name (for add_sheet, rename_sheet, or create).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Output filename without extension (for create or export_pdf).",
                    },
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "slide_edit",
            "description": (
                "Edit, create, reorder, or export presentations (.pptx, .odp, .ppt, .dps) "
                "using the Rust presentation engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "set_shape_text",
                            "add_text_box",
                            "add_slide",
                            "delete_slide",
                            "move_slide",
                            "set_notes",
                            "create",
                            "export_pdf",
                        ],
                        "description": "Operation to perform on the presentation.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to an existing presentation (required except for create).",
                    },
                    "slide_index": {
                        "type": "integer",
                        "description": "0-based slide index.",
                    },
                    "shape_id": {
                        "type": "integer",
                        "description": "Shape ID on the slide (for set_shape_text).",
                    },
                    "paragraphs": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Paragraph lines for the shape (for set_shape_text).",
                    },
                    "text": {
                        "type": "string",
                        "description": "Text content (for add_text_box, set_notes, or new slide body).",
                    },
                    "title": {
                        "type": "string",
                        "description": "Slide title (for add_slide).",
                    },
                    "to_index": {
                        "type": "integer",
                        "description": "Destination 0-based slide index (for move_slide).",
                    },
                    "slides": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "title": {"type": "string"},
                                "body": {"type": "string"},
                                "notes": {"type": "string"},
                            },
                        },
                        "description": "Slides to create in a new deck (for create).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Output filename without extension (for create or export_pdf).",
                    },
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "text_edit",
            "description": (
                "Edit, format JSON, or create plain text, Markdown, HTML, CSV, YAML, or JSON files "
                "using the Rust text engine while preserving encoding and line endings."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "replace_all",
                            "set_text",
                            "append",
                            "format_json",
                            "create",
                        ],
                        "description": "Operation to perform on the text file.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to an existing file (required except for create).",
                    },
                    "find": {
                        "type": "string",
                        "description": "Text to find (for replace_all).",
                    },
                    "replace": {
                        "type": "string",
                        "description": "Replacement text (for replace_all).",
                    },
                    "match_case": {
                        "type": "boolean",
                        "description": "Case-sensitive search (default false).",
                    },
                    "text": {
                        "type": "string",
                        "description": "Text content (for set_text, append, or create).",
                    },
                    "indent": {
                        "type": "integer",
                        "description": "JSON indentation spaces, 0 to minify (default 2).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Filename with extension, e.g. 'notes.md' (for create).",
                    },
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "pdf_edit",
            "description": (
                "Modify PDF files using the Rust PDF engine: merge, extract pages, delete pages, "
                "rotate pages, reorder pages, compress, update metadata, or password-protect."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "merge",
                            "extract_pages",
                            "delete_pages",
                            "rotate_pages",
                            "reorder_pages",
                            "compress",
                            "set_metadata",
                            "protect",
                        ],
                        "description": "PDF transformation to perform.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to the PDF file (required except for merge).",
                    },
                    "paths": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Ordered list of PDF paths to merge (for merge).",
                    },
                    "pages": {
                        "type": "string",
                        "description": "1-based page selection, e.g. '1-3,7' (for extract/delete/rotate).",
                    },
                    "degrees": {
                        "type": "integer",
                        "enum": [90, 180, 270],
                        "description": "Clockwise rotation degrees (for rotate_pages).",
                    },
                    "order": {
                        "type": "string",
                        "description": "Full 1-based page order, e.g. '3,1,2' (for reorder_pages).",
                    },
                    "level": {
                        "type": "string",
                        "enum": ["light", "recommended", "strong"],
                        "description": "Compression preset (for compress).",
                    },
                    "title": {"type": "string", "description": "PDF title metadata."},
                    "author": {"type": "string", "description": "PDF author metadata."},
                    "subject": {"type": "string", "description": "PDF subject metadata."},
                    "user_password": {
                        "type": "string",
                        "description": "Password to lock the PDF with (for protect).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Optional output filename without extension.",
                    },
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "archive_edit",
            "description": (
                "Extract an archive (.zip, .tar, .gz, .tar.gz) or create a new ZIP archive "
                "using the Rust archive engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["extract_all", "create_zip"],
                        "description": "Archive operation to perform.",
                    },
                    "path": {
                        "type": "string",
                        "description": "Absolute path to the archive (for extract_all).",
                    },
                    "paths": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "List of file paths to pack into a ZIP (for create_zip).",
                    },
                    "output_name": {
                        "type": "string",
                        "description": "Output folder name (extract_all) or ZIP name (create_zip).",
                    },
                },
                "required": ["action"],
            },
        },
    },
]

WEB_TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "web_search",
            "description": (
                "Search the internet using DuckDuckGo and Wikipedia for current facts, "
                "definitions, rates, or reference information."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "Search query string.",
                    },
                    "max_results": {
                        "type": "integer",
                        "description": "Maximum search results to return (default 5).",
                    },
                },
                "required": ["query"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "fetch_webpage",
            "description": (
                "Fetch a public webpage URL and return its clean readable text content."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "url": {
                        "type": "string",
                        "description": "HTTP or HTTPS URL to fetch.",
                    },
                    "max_chars": {
                        "type": "integer",
                        "description": "Maximum characters of text to return (default 4000).",
                    },
                },
                "required": ["url"],
            },
        },
    },
]

ALL_TOOLS: list[dict] = DOC_TOOLS + WEB_TOOLS
