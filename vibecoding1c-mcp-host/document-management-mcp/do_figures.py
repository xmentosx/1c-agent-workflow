"""Read a single source illustration in the same bounded worker environment as text."""
from __future__ import annotations

import base64
import io
import json
import re
import subprocess
import sys
from contextlib import closing
from itertools import islice
from pathlib import Path

from do_extract import MAX_FILE_BYTES, check_zip, limit_worker
from do_fragment import FORMATS, normalized

MAX_IMAGE_BYTES = 1_500_000
MAX_SIDE = 1600
FIGURE = re.compile(r"(?<!\w)(?:рис(?:унок|унка|унке|унку|унком|\.)?|fig(?:ure|\.)?)"
                    r"\s*№?\s*(\d+(?:[.-]\d+)*[а-яa-z]?)(?!\w)", re.IGNORECASE)


def caption_number(text):
    match = FIGURE.match(text.strip())
    return match[1].casefold() if match else None


def references(text):
    return {match[1].casefold() for match in FIGURE.finditer(text)}


def caption_matches(text, caption):
    # Require two distinctive shared words and most of the caption's description.
    # An immediate structural association is also required by the caller.
    from snowballstemmer import stemmer

    russian = stemmer("russian")
    words = re.compile(r"[^\W\d_]{4,}", re.UNICODE)
    generic = {"рисунок", "figure", "схема", "пример", "экран", "снимок", "шаги", "окно"}
    def describe(value):
        return {russian.stemWord(word) for word in words.findall(normalized(value)) if word not in generic}

    expected = describe(caption)
    return len(expected & describe(text)) >= max(2, (len(expected) * 2 + 2) // 3)


def encode(image):
    image = image.convert("RGBA" if "A" in image.getbands() or "transparency" in image.info else "RGB")
    image.thumbnail((MAX_SIDE, MAX_SIDE))
    for _ in range(4):
        output = io.BytesIO()
        image.save(output, "PNG")
        if output.tell() <= MAX_IMAGE_BYTES:
            return base64.b64encode(output.getvalue()).decode("ascii")
        image.thumbnail((max(1, image.width * 3 // 4), max(1, image.height * 3 // 4)))
    raise OverflowError


def word_picture(data, location, anchor):
    from docx import Document
    from docx.oxml.ns import qn
    from docx.table import Table
    from docx.opc.constants import RELATIONSHIP_TYPE
    from PIL import Image

    check_zip(data)
    document = Document(io.BytesIO(data))
    target_cell = None
    if "paragraph" in location:
        target_nodes = {document.paragraphs[location["paragraph"] - 1]._p}
    else:
        target_cell = document.tables[location["table"] - 1].rows[location["row"] - 1].cells[location["column"] - 1]
        target_nodes = {p._p for p in target_cell.paragraphs if normalized(anchor) in normalized(p.text)}

    def blocks():
        paragraph_index = table_index = 0
        for item in document.iter_inner_content():
            if isinstance(item, Table):
                table_index += 1
                seen = set()
                for row_index, row in enumerate(item.rows, 1):
                    for column_index, cell in enumerate(row.cells, 1):
                        if cell._tc not in seen:
                            seen.add(cell._tc)
                            cell_location = {"table": table_index, "row": row_index, "column": column_index}
                            yield from ((p, cell._tc, cell_location) for p in cell.paragraphs)
            else:
                paragraph_index += 1
                yield item, None, {"paragraph": paragraph_index}

    entries = []
    targets = []
    for paragraph, cell, image_location in blocks():
        text = paragraph.text.strip()
        drawings = paragraph._p.xpath(".//a:blip")
        if not text and not drawings:
            continue
        if paragraph._p in target_nodes:
            targets.append(len(entries))
        entries.append((paragraph, cell, text, drawings, image_location))
    if len(targets) != 1:
        return "ambiguous", None
    target = targets[0]
    _, cell, _, drawings, _ = entries[target]

    def neighbors(index):
        for other in (index - 1, index + 1):
            if 0 <= other < len(entries) and entries[other][1] is entries[index][1]:
                yield other

    def caption_pictures(index):
        if entries[index][3]:
            return [index]
        return [other for other in neighbors(index) if entries[other][3] and not entries[other][2]]

    caption = ""
    picture = target
    refs = references(anchor)
    if refs:
        matching = [i for i, entry in enumerate(entries) if caption_number(entry[2]) in refs]
        if len(matching) > 1 or len(refs) > 1:
            return "ambiguous", None
        if matching:
            linked = caption_pictures(matching[0])
            if len(linked) != 1 or (drawings and linked[0] != target):
                return ("ambiguous" if linked else "no_match"), None
            picture, caption = linked[0], entries[matching[0]][2]
        elif not drawings:
            return "no_match", None
    elif not drawings:
        if target_cell is not None and sum(bool(entry[2]) and not caption_number(entry[2])
                                           for entry in entries if entry[1] is cell) == 1:
            choices = [i for i, entry in enumerate(entries) if entry[1] is cell and entry[3]]
        else:
            choices = [i for i in neighbors(target) if entries[i][3] and not entries[i][2]]
            descriptions = [(i, entries[j][2]) for i in choices for j in neighbors(i)
                            if caption_number(entries[j][2]) and caption_matches(anchor, entries[j][2])
                            and caption_pictures(j) == [i]]
            choices = [i for i, _ in descriptions]
            if len(descriptions) == 1:
                caption = descriptions[0][1]
        if len(choices) != 1:
            return ("ambiguous" if len(choices) > 1 else "no_match"), None
        picture = choices[0]

    paragraph, _, _, drawings, image_location = entries[picture]
    if len(drawings) != 1:
        return ("ambiguous" if drawings else "no_match"), None
    relationship = paragraph.part.rels.get(drawings[0].get(qn("r:embed")))
    if relationship is None or relationship.is_external or relationship.reltype != RELATIONSHIP_TYPE.IMAGE:
        return "unsupported_image", None
    part = relationship.target_part
    with Image.open(io.BytesIO(part.blob), formats=("PNG", "JPEG", "GIF", "BMP", "TIFF", "WEBP")) as image:
        if image.width * image.height > 16_000_000 or getattr(image, "is_animated", False):
            return "unsupported_image", None
        return "ready", {"caption": caption or None, "source_kind": "embedded",
                         "image_location": image_location, "data": encode(image)}


def bounds(boxes):
    return (min(b[0] for b in boxes), min(b[1] for b in boxes),
            max(b[2] for b in boxes), max(b[3] for b in boxes))


def overlap_x(a, b):
    return min(a[2], b[2]) - max(a[0], b[0])


def same_column(a, b):
    return abs(a[0] - b[0]) <= 18 or overlap_x(a, b) >= min(a[2] - a[0], b[2] - b[0]) * 0.6


def near(a, b, distance):
    return (min(a[2], b[2]) + distance >= max(a[0], b[0])
            and min(a[3], b[3]) + distance >= max(a[1], b[1]))


def pdf_lines(text_page, raw):
    lines, characters, boxes = [], [], []

    def flush():
        if boxes:
            text = "".join(characters).strip()
            if text:
                lines.append((text, bounds(boxes)))
        characters.clear()
        boxes.clear()

    count = text_page.count_chars()
    if count > 20_000:
        raise OverflowError
    for index in range(count):
        code = raw.FPDFText_GetUnicode(text_page, index)
        if code in (10, 13):
            flush()
        elif code:
            char = chr(code)
            if not char.isspace():
                box = text_page.get_charbox(index)
                if boxes and (box[0] - boxes[-1][2] > 28
                              or min(box[3], boxes[-1][3]) + 3 < max(box[1], boxes[-1][1])):
                    flush()
                boxes.append(box)
            characters.append(char)
    flush()
    return lines


def locate_lines(lines, anchor):
    indexed = []
    cursor = 0
    for text, box in lines:
        end = cursor + len(normalized(text))
        indexed.append((cursor, end, box))
        cursor = end + 1
    text = " ".join(normalized(line) for line, _ in lines)
    needle = normalized(anchor)
    start = text.find(needle)
    if start < 0 or text.find(needle, start + 1) >= 0:
        return None
    selected = [box for left, right, box in indexed if left < start + len(needle) and right > start]
    if not selected or len(selected) > 3 or any(not same_column(selected[0], box) for box in selected):
        return None
    return bounds(selected)


def pdf_region(page, raw, lines, caption_index):
    caption, label = lines[caption_index]
    left, bottom, right, top = page.get_bbox()
    width, height = right - left, top - bottom
    minimum_y = max(bottom, label[3] - 4)
    maximum_y = min(top, minimum_y + min(340, height * 0.65))
    # A previous caption in the same column bounds the region. Above that
    # caption belong the preceding figure's objects.
    earlier = [box[3] for text, box in lines if box[1] > label[3]
               and same_column(label, box) and caption_number(text)]
    if earlier:
        maximum_y = min(maximum_y, min(earlier))
    allowed = (raw.FPDF_PAGEOBJ_IMAGE, raw.FPDF_PAGEOBJ_PATH, raw.FPDF_PAGEOBJ_FORM)
    visuals = []
    for count, item in enumerate(islice(page.get_objects(max_depth=1), 2501), 1):
        if count > 2500:
            raise OverflowError
        if item.type not in allowed:
            continue
        box = item.get_bounds()
        if (minimum_y <= box[1] < maximum_y and box[3] <= maximum_y
                and left <= box[0] <= box[2] <= right and box[2] - box[0] < width * 0.96):
            visuals.append(box)
    # First identify the lower edge of the figure aligned with its caption.
    seeds = [box for box in visuals if overlap_x(box, label) > 0
             and box[1] - label[3] < 34 and box[2] - box[0] >= 12]
    if not seeds:
        return "no_match", None
    selected = [min(seeds, key=lambda box: box[1])]
    remaining = [box for box in visuals if box != selected[0]]
    for edge in selected:
        touching = [box for box in remaining if near(box, edge, 12)]
        selected.extend(touching)
        remaining = [box for box in remaining if box not in touching]
    if any(box not in selected for box in seeds):
        return "ambiguous", None
    artwork = bounds(selected)
    if artwork[2] - artwork[0] < 40 or artwork[3] - artwork[1] < 24:
        return "no_match", None
    crop = bounds([artwork, label])
    for index, (_, box) in enumerate(lines):
        if index == caption_index or not near(crop, box, 0):
            continue
        # Text wholly inside the artwork belongs to the diagram. A line
        # crossing the crop or lying in the caption gap can be a nearby step.
        if not (artwork[0] <= box[0] and artwork[1] <= box[1]
                and box[2] <= artwork[2] and box[3] <= artwork[3]):
            return "ambiguous", None
    if any(near(crop, box, 0) for box in remaining):
        return "ambiguous", None
    x0, y0, x1, y1 = crop
    crop = (max(left, x0 - 4), max(bottom, y0 - 4), min(right, x1 + 4), min(top, y1 + 4))
    return "ready", (caption, crop)


def pdf_picture(data, location, anchor):
    import pypdfium2 as pdfium
    from pypdfium2 import raw

    with pdfium.PdfDocument(data) as document:
        with closing(document[location["page"] - 1]) as page:
            if page.get_rotation():
                return "unsupported_layout", None
            with closing(page.get_textpage()) as text_page:
                lines = pdf_lines(text_page, raw)
            if not lines:
                return "no_text", None
            target = locate_lines(lines, anchor)
            if target is None:
                return "ambiguous", None
            refs = references(anchor)
            numbered = [i for i, (text, _) in enumerate(lines) if caption_number(text)]
            if refs:
                if len(refs) > 1:
                    return "ambiguous", None
                candidates = [i for i in numbered if caption_number(lines[i][0]) in refs]
            else:
                candidates = [i for i in numbered if same_column(lines[i][1], target)
                              and lines[i][1][3] < target[1] and caption_matches(anchor, lines[i][0])]
            if len(candidates) != 1:
                return ("ambiguous" if candidates else "no_match"), None
            status, region = pdf_region(page, raw, lines, candidates[0])
            if region is None:
                return status, None
            caption, (x0, y0, x1, y1) = region
            if not refs and not 0 <= target[1] - y1 <= 24:
                return "no_match", None
            l, b, r, t = page.get_bbox()
            scale = min(2, MAX_SIDE / max(x1 - x0, y1 - y0))
            with closing(page.render(scale=scale, crop=(x0 - l, y0 - b, r - x1, t - y1),
                                     may_draw_forms=False, limit_image_cache=True)) as bitmap:
                encoded = encode(bitmap.to_pil())
            box = [round(coordinate, 2) for coordinate in (x0, y0, x1, y1)]
            return "ready", {"caption": caption, "source_kind": "page_crop", "bounds_pt": box, "data": encoded}


def illustration(extension, data, location, anchor):
    # The quote is document content. Pass it by stdin so it stays out of argv.
    header = json.dumps([location, anchor]).encode() + b"\n"
    try:
        result = subprocess.run(
            [sys.executable, "-X", "utf8", "-B", str(Path(__file__).resolve()), extension],
            input=header + data, capture_output=True, timeout=30, check=False,
        )
        if result.returncode == 0:
            status, figure = json.loads(result.stdout)
            return status, figure
    except subprocess.TimeoutExpired:
        return "limit", None
    return "parse_error", None


if __name__ == "__main__":
    limit_worker()
    if len(sys.argv) != 2 or sys.argv[1] not in FORMATS:
        sys.exit(2)
    try:
        location, anchor = json.loads(sys.stdin.buffer.readline(16_384))
        data = sys.stdin.buffer.read(MAX_FILE_BYTES + 1)
        if len(data) > MAX_FILE_BYTES:
            raise OverflowError
        reader = word_picture if sys.argv[1] == "docx" else pdf_picture
        payload = reader(data, location, anchor)
    except (MemoryError, OverflowError):
        payload = "limit", None
    except Exception:
        payload = "parse_error", None
    sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
