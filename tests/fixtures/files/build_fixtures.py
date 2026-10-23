"""Regenerate the tiny synthetic fixtures; no user documents or secrets."""

import io
import struct
import tarfile
import zipfile
from pathlib import Path

from docx import Document
from openpyxl import Workbook
from PIL import Image, ImageDraw, ImageFont
from pptx import Presentation
from pptx.util import Inches
from pypdf import PdfWriter
from pypdf.generic import DictionaryObject, NameObject, DecodedStreamObject

root = Path(__file__).parent
(root / "sample.txt").write_text("Café reader\n", encoding="utf-16")
(root / "sample.py").write_text('print("Code reader")\n')
writer = PdfWriter()
for text in ("PDF reader", "Second page"):
    page = writer.add_blank_page(width=400, height=200)
    font = DictionaryObject({NameObject("/Type"): NameObject("/Font"),
                             NameObject("/Subtype"): NameObject("/Type1"),
                             NameObject("/BaseFont"): NameObject("/Helvetica")})
    page[NameObject("/Resources")] = DictionaryObject({
        NameObject("/Font"): DictionaryObject({NameObject("/F1"): font})})
    stream = DecodedStreamObject()
    stream.set_data(f"BT /F1 24 Tf 20 100 Td ({text}) Tj ET".encode())
    page[NameObject("/Contents")] = stream
writer.write(root / "sample.pdf")
writer.encrypt("fixture-password")
writer.write(root / "encrypted.pdf")

doc = Document()
doc.add_paragraph("Document reader")
table = doc.add_table(rows=2, cols=2)
for row, values in zip(table.rows, (("Item", "Amount"), ("One", "10"))):
    for cell, value in zip(row.cells, values):
        cell.text = value
doc.save(root / "sample.docx")
workbook = Workbook()
worksheet = workbook.active
worksheet.append(["Spreadsheet reader", "Amount"])
worksheet.append(["One", 10])
workbook.save(root / "sample.xlsx")
slides = Presentation()
slide = slides.slides.add_slide(slides.slide_layouts[5])
slide.shapes.title.text = "Slides reader"
table = slide.shapes.add_table(2, 2, Inches(1), Inches(2), Inches(6), Inches(2)).table
for row, values in zip(table.rows, (("Item", "Amount"), ("One", "10"))):
    for cell, value in zip(row.cells, values):
        cell.text = value
slides.save(root / "sample.pptx")
image = Image.new("RGB", (900, 200), "white")
font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 70)
ImageDraw.Draw(image).text((40, 40), "READER SAMPLE", font=font, fill="black")
image.save(root / "sample.png")
with zipfile.ZipFile(root / "sample.pages", "w") as archive:
    archive.write(root / "sample.pdf", "QuickLook/Preview.pdf")
with zipfile.ZipFile(root / "sample.zip", "w") as archive:
    archive.writestr("inside.txt", "Archive reader")
with tarfile.open(root / "sample.tar", "w") as archive:
    raw = b"Tar reader"
    member = tarfile.TarInfo("inside.txt")
    member.size = len(raw)
    archive.addfile(member, io.BytesIO(raw))
with zipfile.ZipFile(root / "bomb.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("bomb.txt", b"a" * (1024 * 1024))
# The encrypted flag is sufficient to exercise pre-decompression refusal.
raw = bytearray((root / "sample.zip").read_bytes())
struct.pack_into("<H", raw, 6, 1)
central = raw.index(b"PK\x01\x02")
struct.pack_into("<H", raw, central + 8, 1)
(root / "encrypted.zip").write_bytes(raw)
