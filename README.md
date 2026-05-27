# AI Hybrid Chat System

This repository contains a unified, multi-modal AI system. It features a FastAPI backend and a fully cross-platform Flutter frontend that acts as the single unified user interface for both Web and Desktop/Mobile.

## 📂 Project Structure

```text
d:\AI\
├── backend/            # FastAPI python server handling Ollama, OpenRouter, and Web Search
└── frontend/           # Unified cross-platform Flutter Application (BD_AI)
```

---

## 🚀 Key Benefits

- **Unified Multi‑modal AI**: Handles text, image, and file inputs through a single FastAPI backend.
- **Asynchronous Architecture**: Network calls (OpenRouter, Ollama, search, OCR) run asynchronously.
- **Session‑based Follow‑ups**: Upload a document or image once, then ask follow‑up questions.
- **Single UI Codebase**: Write once, run anywhere. The beautifully designed Flutter frontend acts as a unified client for browsers, mobile phones, and desktop environments.

---

## 🛠️ Step-by-Step Run Guide

### 1. Run Ollama (Local Models)
To support local models and offline fallbacks, you need to have Ollama running in the background.

1. Install Ollama from [ollama.com](https://ollama.com).
2. Download required models:
   ```bash
   ollama pull llama3
   ollama pull llava
   ```

### 2. Run the FastAPI Backend Server

1. Navigate to the Backend Directory:
   ```bash
   cd d:\AI\backend
   ```
2. Create & Activate a Virtual Environment (Optional but recommended):
   ```bash
   python -m venv venv
   .\venv\Scripts\activate   # Windows
   ```
3. Install Dependencies:
   ```bash
   pip install -r requirements.txt
   ```
4. Start the Backend Server:
   ```bash
   uvicorn server:app --host 0.0.0.0 --port 8000 --reload
   ```

### 3. Run the Unified Flutter Frontend

1. Navigate to the Frontend Directory:
   ```bash
   cd d:\AI\frontend
   ```
2. Start the Frontend App (e.g., in Chrome for Web):
   ```bash
   flutter run -d chrome
   ```
3. Or run as a Desktop app:
   ```bash
   flutter run -d windows
   ```
