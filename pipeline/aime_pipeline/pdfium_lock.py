"""pdfium (the PDF library behind pypdfium2) is not thread-safe: two threads using it at once
can crash Python outright, with no error message. Every use goes through this lock."""

import threading

PDFIUM = threading.RLock()
