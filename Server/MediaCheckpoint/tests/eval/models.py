"""The eval harness scores with the service's own adapters (classifier/scorers.py)."""
import os
import sys

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", "/app"))
from scorers import *  # noqa: E402,F401,F403
from scorers import clip_text, load  # noqa: E402,F401
