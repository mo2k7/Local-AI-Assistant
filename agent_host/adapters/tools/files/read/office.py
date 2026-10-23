"""Read-only Office readers, preserving tables and bounding page dimensions."""

import zipfile
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.archive import OFFICE_MAX_RATIO, validate_zip
from agent_host.adapters.tools.files.read.common import markdown_table, paginate, unavailable


def read_office(stream: BinaryIO, kind: str, arguments: dict[str, Any]) -> dict[str, Any]:
    with zipfile.ZipFile(stream) as archive:
        problem = validate_zip(archive, max_ratio=OFFICE_MAX_RATIO)
        if problem:
            return unavailable(kind, problem)
    stream.seek(0)
    page = int(arguments.get("page", 1))
    tables = []
    omissions: list[str] = []
    if kind == "docx":
        from docx import Document
        document = Document(stream)
        # Keep each page small enough to paginate without retaining unbounded output.
        blocks = list(document.iter_inner_content())
        count = max(1, (len(blocks) + 49) // 50)
        if page > count:
            return unavailable(kind, f"Page must be between 1 and {count}.")
        text = []
        for block in blocks[(page - 1) * 50:page * 50]:
            if hasattr(block, "rows"):
                table = markdown_table([[cell.text for cell in row.cells[:51]]
                                        for row in block.rows[:201]], omissions=omissions)
                tables.append(table)
                text.append(f"[Table {len(tables)}]")  # The table itself is in `tables`.
            else:
                text.append(block.text)
        return paginate(kind, "\n\n".join(text), arguments, tables=tables, pages=count,
                        next_page=page + 1 if page < count else None, omissions=omissions)
    if kind == "xlsx":
        from openpyxl import load_workbook
        workbook = load_workbook(stream, read_only=True, data_only=True, keep_links=False)
        try:
            sheet = arguments.get("sheet") or workbook.sheetnames[0]
            worksheet = workbook[str(sheet)]
            count = max(1, ((worksheet.max_row or 1) + 99) // 100)
            if page > count:
                return unavailable(kind, f"Page must be between 1 and {count}.")
            rows = list(worksheet.iter_rows(min_row=(page - 1) * 100 + 1, max_row=page * 100,
                                           max_col=min(51, worksheet.max_column or 1),
                                           values_only=True))
            table = markdown_table([list(row) for row in rows], omissions=omissions)
            # The sheet is one table: send it once, as the text.
            result = paginate(kind, table, {**arguments, "sheet": sheet},
                              pages=count, next_page=page + 1 if page < count else None,
                              omissions=omissions)
            result["sheets"] = workbook.sheetnames[:100]
            return result
        finally:
            workbook.close()
    from pptx import Presentation
    presentation = Presentation(stream)
    count = len(presentation.slides)
    if page > count:
        return unavailable(kind, f"Page must be between 1 and {count}.")
    texts = []
    for shape in presentation.slides[page - 1].shapes:
        if shape.has_text_frame:
            texts.append(shape.text)
        if shape.has_table:
            table = markdown_table([[cell.text for cell in list(row.cells)[:51]]
                                    for row in list(shape.table.rows)[:201]], omissions=omissions)
            tables.append(table)
            texts.append(f"[Table {len(tables)}]")
    return paginate(kind, "\n\n".join(texts), arguments, tables=tables, pages=count,
                    next_page=page + 1 if page < count else None, omissions=omissions)
