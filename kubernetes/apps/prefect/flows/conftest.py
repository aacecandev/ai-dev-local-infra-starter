"""Test path: the shared Titanic modules (mounted at /opt/titanic in the worker, REQ-021)."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "titanic-code"))
