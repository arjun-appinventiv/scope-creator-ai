import { Document, Paragraph, TextRun, HeadingLevel, AlignmentType, Packer } from "docx";
import { saveAs } from "file-saver";

export const exportScopeOfWorkToWord = async (scopeOfWork: string) => {
  const paragraphs: Paragraph[] = [];

  const lines = scopeOfWork.split('\n');

  lines.forEach((line) => {
    // H1 headers
    if (line.startsWith('# ')) {
      paragraphs.push(
        new Paragraph({
          text: line.substring(2),
          heading: HeadingLevel.HEADING_1,
          spacing: { before: 400, after: 200 },
        })
      );
    }
    // H2 headers
    else if (line.startsWith('## ')) {
      paragraphs.push(
        new Paragraph({
          text: line.substring(3),
          heading: HeadingLevel.HEADING_2,
          spacing: { before: 300, after: 150 },
        })
      );
    }
    // H3 headers
    else if (line.startsWith('### ')) {
      paragraphs.push(
        new Paragraph({
          text: line.substring(4),
          heading: HeadingLevel.HEADING_3,
          spacing: { before: 200, after: 100 },
        })
      );
    }
    // Bold text
    else if (line.startsWith('**') && line.endsWith('**')) {
      paragraphs.push(
        new Paragraph({
          children: [
            new TextRun({
              text: line.substring(2, line.length - 2),
              bold: true,
            }),
          ],
          spacing: { before: 100, after: 100 },
        })
      );
    }
    // List items (bullet points)
    else if (line.startsWith('- ')) {
      paragraphs.push(
        new Paragraph({
          text: line.substring(2),
          bullet: { level: 0 },
          spacing: { before: 50, after: 50 },
        })
      );
    }
    // Numbered lists
    else if (/^\d+\.\s/.test(line)) {
      paragraphs.push(
        new Paragraph({
          text: line.substring(line.indexOf('.') + 2),
          numbering: { reference: "default-numbering", level: 0 },
          spacing: { before: 50, after: 50 },
        })
      );
    }
    // Horizontal rule (skip)
    else if (line === '---') {
      paragraphs.push(
        new Paragraph({
          text: "",
          spacing: { before: 200, after: 200 },
          border: {
            bottom: {
              color: "CCCCCC",
              space: 1,
              style: "single",
              size: 6,
            },
          },
        })
      );
    }
    // Empty line
    else if (line.trim() === '') {
      paragraphs.push(
        new Paragraph({
          text: "",
        })
      );
    }
    // Regular paragraph
    else {
      paragraphs.push(
        new Paragraph({
          text: line,
          spacing: { before: 100, after: 100 },
        })
      );
    }
  });

  const doc = new Document({
    sections: [
      {
        properties: {},
        children: paragraphs,
      },
    ],
    numbering: {
      config: [
        {
          reference: "default-numbering",
          levels: [
            {
              level: 0,
              format: "decimal",
              text: "%1.",
              alignment: AlignmentType.START,
            },
          ],
        },
      ],
    },
  });

  const blob = await Packer.toBlob(doc);
  saveAs(blob, "Scope_of_Work.docx");
};
