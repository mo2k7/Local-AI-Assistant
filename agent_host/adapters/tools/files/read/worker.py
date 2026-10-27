"""Process isolation for untrusted document parsers (CPU, data-memory and wall limits)."""

import json
import os
import resource
import sys

from agent_host.adapters.tools.files.read.common import IMAGE_TYPES, unavailable


#: The one-time OCR model compile costs about 9 s of CPU, close to a read's 10 s limit.
WARM_UP_CPU_SECONDS = 120


def main() -> None:
    if sys.argv[1:] == ["--warm"]:
        # The OCR warm-up: no owner input, a blank image of its own. Its own CPU budget; the
        # same temporary-file budget as an image read (the compile writes its cache).
        resource.setrlimit(resource.RLIMIT_CPU, (WARM_UP_CPU_SECONDS, WARM_UP_CPU_SECONDS + 2))
        resource.setrlimit(resource.RLIMIT_FSIZE, (16 * 1024**2, 16 * 1024**2))
        try:
            from agent_host.adapters.tools.files.read.image_ocr import warm_up
            result = warm_up()
        except Exception:
            result = {"warmed": False}
        print(json.dumps(result))
        return
    # Applied before importing document libraries. No parser failure reaches the host.
    resource.setrlimit(resource.RLIMIT_CPU, (10, 12))
    kind = sys.argv[2]
    # Accurate Vision OCR compiles a local model on first use. Keep the temporary
    # file budget bounded; other formats retain their original 4 MiB limit.
    file_limit = (16 if kind in IMAGE_TYPES else 4) * 1024**2
    resource.setrlimit(resource.RLIMIT_FSIZE, (file_limit, file_limit))
    arguments = json.loads(sys.stdin.read(65536))
    try:
        with os.fdopen(int(sys.argv[1]), "rb") as stream:
            if kind == "pdf":
                from agent_host.adapters.tools.files.read.pdf import read_pdf
                result = read_pdf(stream, arguments)
            elif kind in {"docx", "xlsx", "pptx"}:
                from agent_host.adapters.tools.files.read.office import read_office
                result = read_office(stream, kind, arguments)
            elif kind in {"pages", "numbers", "key"}:
                from agent_host.adapters.tools.files.read.iwork import read_iwork
                result = read_iwork(stream, arguments)
            elif kind in IMAGE_TYPES:
                from agent_host.adapters.tools.files.read.image_ocr import read_image
                result = read_image(stream, arguments)
            elif kind in {"zip", "tar", "gz", "tgz", "bz2", "xz"}:
                from agent_host.adapters.tools.files.read.archive import read_archive
                result = read_archive(stream, arguments)
            else:
                from agent_host.adapters.tools.files.read.fallback import read_fallback
                result = read_fallback(stream, kind, arguments)
    except Exception:
        result = unavailable(kind, "Can't read this document: invalid, unsupported or over parser limits.")
    print(json.dumps(result, ensure_ascii=True))


if __name__ == "__main__":
    main()
