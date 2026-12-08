"""Entrypoint WSGI/ASGI de Vercel Serverless para el Backend FastAPI."""
import os
import sys

# Asegura que los módulos de la raíz (main, database, auth, routers) sean importables en Vercel
ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT_DIR not in sys.path:
    sys.path.insert(0, ROOT_DIR)

from main import app  # noqa: E402, F401
