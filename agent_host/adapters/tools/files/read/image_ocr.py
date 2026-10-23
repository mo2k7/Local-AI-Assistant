"""On-device Apple Vision OCR; never uploads images."""

from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.common import paginate, unavailable


def read_image(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    import Foundation
    import Quartz
    import Vision

    raw = stream.read(30 * 1024**2 + 1)
    if len(raw) > 30 * 1024**2:
        return unavailable("image", "Image exceeds the OCR size limit.")
    data = Foundation.NSData.dataWithBytes_length_(raw, len(raw))
    source = Quartz.CGImageSourceCreateWithData(data, None)
    if source is None:
        return unavailable("image", "Can't decode this image.")
    properties = Quartz.CGImageSourceCopyPropertiesAtIndex(source, 0, None) or {}
    width = properties.get(Quartz.kCGImagePropertyPixelWidth, 0)
    height = properties.get(Quartz.kCGImagePropertyPixelHeight, 0)
    if width * height > 40_000_000:
        return unavailable("image", "Image exceeds the OCR pixel limit.")
    image = Quartz.CGImageSourceCreateImageAtIndex(source, 0, None)
    request = Vision.VNRecognizeTextRequest.alloc().init()
    request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
    request.setUsesLanguageCorrection_(True)
    request.setUsesCPUOnly_(True)
    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(
        image, Foundation.NSDictionary.dictionary()
    )
    success, error = handler.performRequests_error_([request], None)
    if not success:
        return unavailable("image", "On-device text recognition failed.")
    text = "\n".join(str(observation.topCandidates_(1)[0].string())
                     for observation in request.results() or [] if observation.topCandidates_(1))
    return paginate("image", text, arguments)
