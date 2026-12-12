import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';

import 'doc_kind.dart';

/// Each starter populates the same in-memory document as a blank editor.
/// No files are created until the user chooses Save.
enum OfficeTemplate {
  letter(DocKind.word, 'Business letter', 'Address, subject and signature'),
  minutes(DocKind.word, 'Meeting notes', 'Decisions, owners and next steps'),
  budget(
    DocKind.sheet,
    'Monthly budget',
    'Compare planned and actual spending',
  ),
  invoice(DocKind.sheet, 'Invoice', 'Line totals and amount due'),
  proposal(
    DocKind.slides,
    'Project proposal',
    'Four slides with speaker notes',
  ),
  review(DocKind.slides, 'Progress update', 'Highlights, risks and next steps');

  const OfficeTemplate(this.kind, this.label, this.description);
  final DocKind kind;
  final String label;
  final String description;

  String get extension => switch (kind) {
    DocKind.word => 'docx',
    DocKind.sheet => 'xlsx',
    _ => 'pptx',
  };

  void populateWord(WordDocument doc) {
    const heading = RunStyle(bold: true, color: 0xff2353aa, size: 15);
    const title = RunStyle(bold: true, color: 0xff173562, size: 23);
    const body = RunStyle(size: 12);
    NewParagraph line(String text, [RunStyle style = body]) =>
        NewParagraph([TextEdit(text, style)]);
    final id = doc.blocks(0, 1).first.id;
    doc.setParagraphs(
      id,
      id,
      this == letter
          ? [
              line('[Your name]', title),
              line('[Address]  •  [Email]  •  [Phone]'),
              line(''),
              line('[Date]'),
              line('[Recipient and organisation]'),
              line('[Postal address]'),
              line(''),
              line('[Subject]', heading),
              line('Dear [Name],'),
              line('[Explain the reason for writing.]'),
              line('[Give the details and the response you need.]'),
              line(''),
              line('Yours sincerely,'),
              line('[Signature]'),
            ]
          : [
              line('Meeting notes', title),
              line('[Date]  •  [Location]'),
              line('Present  /  [Names]'),
              line('Agenda', heading),
              line('[Topics to discuss]'),
              line('Decisions', heading),
              line('[What was agreed and why]'),
              line('Action items', heading),
              line('[Owner]  •  [Action]  •  [Due date]'),
              line('Next meeting', heading),
              line('[Date and time]'),
            ],
    );
  }

  void populateSheet(SheetBook book) {
    final billing = this == invoice;
    const categories = [
      'Housing',
      'Groceries',
      'Transport',
      'Health',
      'Education',
      'Other',
    ];
    book.apply({'op': 'renameSheet', 'sheet': 0, 'name': label});
    book.apply({
      'op': 'colWidth',
      'sheet': 0,
      'first': 0,
      'last': 0,
      'width': 22.0,
    });
    book.apply({
      'op': 'colWidth',
      'sheet': 0,
      'first': 1,
      'last': 3,
      'width': 15.0,
    });
    book.apply({
      'op': 'setBlock',
      'sheet': 0,
      'row': 0,
      'col': 0,
      'rows': [
        [label, '', '', ''],
        [
          billing ? 'Bill to' : 'Month',
          billing ? '[Client]' : '[Month]',
          billing ? 'Invoice no.' : '',
          '',
        ],
        billing
            ? ['Description', 'Quantity', 'Unit price', 'Amount']
            : ['Category', 'Planned', 'Actual', 'Remaining'],
        for (var i = 4; i <= 9; i++)
          [
            billing ? '' : categories[i - 4],
            '',
            '',
            billing ? '=B$i*C$i' : '=B$i-C$i',
          ],
        [
          billing ? 'Amount due' : 'Total',
          if (billing) ...['', ''] else ...['=SUM(B4:B9)', '=SUM(C4:C9)'],
          '=SUM(D4:D9)',
        ],
      ],
    });
    void format(List<List<int>> ranges, Map<String, Object> patch) {
      book.apply({
        'op': 'format',
        'sheet': 0,
        'ranges': ranges,
        'patch': patch,
      });
    }

    format(
      [
        [0, 0, 0, 3],
        [2, 0, 2, 3],
      ],
      {'bold': true, 'color': '#FFFFFF', 'fill': '#176043'},
    );
    format(
      [
        [3, 3, 8, 3],
      ],
      {'fill': '#F0F8F4'},
    );
    format(
      [
        [9, 0, 9, 3],
      ],
      {'bold': true, 'color': '#123F33', 'fill': '#D1EBDF'},
    );
    format(
      [
        [3, billing ? 2 : 1, 9, 3],
      ],
      {'numFmt': '#,##0.00'},
    );
    book.recalculate();
  }

  void populateSlides(SlideDeck deck) {
    final pages = this == proposal
        ? [
            (
              'Project proposal',
              '[Project name]  /  [Presenter]',
              'Introduce the team and the decision you need.',
            ),
            (
              'Opportunity',
              '[Who needs help?]\n[What happens today?]',
              'Use one example from a customer.',
            ),
            (
              'Approach',
              '[Proposed change]\n[Expected impact]',
              'Explain how you will measure the outcome.',
            ),
            (
              'Delivery plan',
              '[Milestones and owners]\n[Budget and decision]',
              'Confirm the next action and date.',
            ),
          ]
        : [
            (
              'Progress update',
              '[Team]  /  [Date]',
              'Summarise the overall status.',
            ),
            (
              'Highlights',
              '[Results]\n[What changed?]',
              'Compare results to the previous period.',
            ),
            (
              'Risks',
              '[Issue and impact]\n[Mitigation]',
              'Ask for help where needed.',
            ),
            (
              'Next steps',
              '[Priority]\n[Owner and target date]',
              'Agree on the next checkpoint.',
            ),
          ];
    for (final (index, page) in pages.indexed) {
      if (index > 0) deck.addSlide(after: index - 1);
      final boxes = deck.scene(index).items.where((s) => s.editable).toList();
      for (final (position, text) in [page.$1, page.$2].indexed) {
        int? shape;
        if (position < boxes.length) {
          shape = boxes[position].id;
          deck.setText(index, shape, text.split('\n'));
        } else {
          shape = deck
              .addTextBox(
                index,
                48,
                position == 0 ? 42 : 150,
                600,
                position == 0 ? 84 : 190,
                text,
              )
              .shape;
        }
        if (shape != null) {
          deck.formatText(
            index,
            shape,
            size: position == 0 ? 34 : 22,
            bold: position == 0,
            color: position == 0
                ? (this == proposal ? 0xff153662 : 0xff145547)
                : 0xff344965,
          );
        }
      }
      deck.setNotes(index, page.$3);
    }
  }
}
