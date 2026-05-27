from fastapi import FastAPI, UploadFile, File, Form, Request
from typing import Optional
from fastapi.responses import StreamingResponse
from pydantic import BaseModel
import base64
import requests
import os
from PIL import Image
import pytesseract
import json
from datetime import datetime
from io import BytesIO
from openai import OpenAI
from fastapi.middleware.cors import CORSMiddleware
from ddgs import DDGS
from dotenv import load_dotenv
from bs4 import BeautifulSoup
import httpx
import threading
import asyncio

def truncate_response(text: str, max_len: int = 500) -> str:
    """Return a shortened version of *text* up to *max_len* characters.
    If *text* is longer, it is trimmed at the nearest whitespace.
    """
    if len(text) <= max_len:
        return text
    # Trim at last space before max_len to avoid cutting words
    trimmed = text[:max_len].rsplit(' ', 1)[0]
    return trimmed + '...'


load_dotenv()

# In‑memory store for the last uploaded content per client IP
session_store = {}
store_lock = threading.Lock()

app = FastAPI()

# --- Configuration ---
OPENROUTER_API_KEY = os.getenv("OPENROUTER_API_KEY")
GOOGLE_API_KEY = os.getenv("GOOGLE_API_KEY")
GOOGLE_CX_ID = os.getenv("GOOGLE_CX_ID")
OLLAMA_MODEL = os.getenv("OLLAMA_MODEL", "llama3")
VISION_OLLAMA_MODEL = os.getenv("VISION_OLLAMA_MODEL", "llama3.2-vision:11b")
TEXT_MODEL = os.getenv("OPENROUTER_TEXT_MODEL", "google/gemini-2.0-flash-001")
VISION_MODEL = os.getenv("OPENROUTER_VISION_MODEL", "meta-llama/llama-3.2-11b-vision-instruct:free")
client = OpenAI(base_url="https://openrouter.ai/api/v1", api_key=OPENROUTER_API_KEY) if OPENROUTER_API_KEY and OPENROUTER_API_KEY != "your_openrouter_api_key_here" else None

# This defines the shape of a standard text request
class TextRequest(BaseModel):
    prompt: str

# --- Middleware ---
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # for testing (later restrict)
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# --- WEB SEARCH TOOLS ---
async def fetch_url_text(url: str) -> str:
    """Async fetch and parse text from a URL using BeautifulSoup."""
    headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8"
    }
    try:
        async with httpx.AsyncClient(timeout=8, follow_redirects=True, headers=headers) as client:
            resp = await client.get(url)
            resp.raise_for_status()
            soup = BeautifulSoup(resp.text, 'html.parser')
            # Remove scripts and styles
            for script in soup(["script", "style", "nav", "footer", "header"]):
                script.decompose()
            text = soup.get_text(separator=' ', strip=True)
            return text[:12000]  # Increased to 12000 chars to ensure we reach camera/battery specs at the bottom of pages
    except Exception as e:
        print(f"Failed to scrape {url}: {e}")
        return ""

async def google_search(query: str) -> list[dict]:
    """Async search using Google Custom Search JSON API."""
    if not GOOGLE_API_KEY or not GOOGLE_CX_ID:
        return []
    url = "https://www.googleapis.com/customsearch/v1"
    params = {"q": query, "key": GOOGLE_API_KEY, "cx": GOOGLE_CX_ID, "num": 5}
    timeout_sec = int(os.getenv("GOOGLE_SEARCH_TIMEOUT", "10"))
    try:
        async with httpx.AsyncClient(timeout=timeout_sec) as client:
            resp = await client.get(url, params=params)
            resp.raise_for_status()
            data = resp.json()
            items = data.get("items", [])
            return [
                {
                    "title": item.get("title", ""),
                    "body": item.get("snippet", ""),
                    "href": item.get("link", ""),
                }
                for item in items
            ]
    except Exception as e:
        print(f"Google search failed: {e}")
        return []


async def duckduckgo_search(query: str) -> list[dict]:
    """Async search using DuckDuckGo (fallback)."""
    try:
        loop = asyncio.get_event_loop()
        def sync_search():
            with DDGS() as ddgs:
                return list(ddgs.text(query, region="wt-wt", safesearch="moderate", max_results=5))
        results = await loop.run_in_executor(None, sync_search)
        return [
            {
                "title": r.get("title", ""),
                "body": r.get("body", ""),
                "href": r.get("href", ""),
            }
            for r in results
        ]
    except Exception as e:
        print(f"DuckDuckGo search failed: {e}")
        return []


async def perform_web_search(query: str) -> str:
    """Async web search: Google first, DuckDuckGo fallback, then deeply scrapes the top 2 URLs."""
    search_query = build_search_query(query)
    print(f"Searching the web for: {search_query}")

    results = await google_search(search_query)
    source = "Google"

    if not results:
        print("Google returned no results, trying DuckDuckGo...")
        results = await duckduckgo_search(search_query)
        source = "DuckDuckGo"

    if not results:
        print("No search results found.")
        return ""

    # Deeply scrape the top 2 links concurrently to get full specs
    top_urls = [r["href"] for r in results[:2] if r.get("href")]
    print(f"Deep scraping top {len(top_urls)} URLs...")
    scraped_texts = await asyncio.gather(*(fetch_url_text(url) for url in top_urls))

    search_text = f"Here is the latest live information from the web (via {source}):\n"
    for i, r in enumerate(results, 1):
        search_text += f"\n--- Result {i} ---\n"
        search_text += f"Title: {r.get('title', 'N/A')}\n"
        search_text += f"Snippet: {r.get('body', 'N/A')}\n"
        search_text += f"Source URL: {r.get('href', 'N/A')}\n"
        # If we successfully scraped the deep text for this result, inject it
        if i - 1 < len(scraped_texts) and scraped_texts[i - 1]:
            search_text += f"Full Scraped Page Text:\n{scraped_texts[i - 1]}\n"

    print(f"Found {len(results)} results via {source} with deep scraping.")
    return search_text


def build_search_query(prompt: str) -> str:
    prompt_lower = prompt.lower()
    current_year = str(datetime.now().year)
    
    # If it's a comparison, keep it simple so search engines don't get confused by the year/official terms
    if "compare" in prompt_lower or " vs " in prompt_lower or " vs. " in prompt_lower:
        return f"{prompt} specs"
        
    if any(word in prompt_lower for word in ["spec", "specs", "specification", "phone", "xiaomi", "samsung", "iphone"]):
        return f"{prompt} specs {current_year}"
        
    if any(word in prompt_lower for word in ["price", "release", "launch", "latest", "current", "new"]):
        return f"{prompt} {current_year}"
        
    return f"{prompt}"


def ask_ollama(prompt: str) -> str:
    url = "http://localhost:11434/api/generate"
    payload = {
        "model": OLLAMA_MODEL,
        "prompt": prompt,
        "stream": False,
        "options": {
            "temperature": 0.3,
            "num_predict": 8192
        }
    }
    response = requests.post(url, json=payload, timeout=180)
    response.raise_for_status()
    data = response.json()
    return data.get("response", "").strip() or "The local model returned an empty response."


def ask_openrouter_text(prompt: str) -> str:
    if client is None:
        print("⚠️ OpenRouter client is None (no valid API key), using Ollama.")
        return ask_ollama(prompt)
    try:
        response = client.chat.completions.create(
            model=TEXT_MODEL,
            messages=[
                {
                    "role": "system",
                    "content": "Answer accurately using the provided live context. Prefer concrete specs, sources, and verified facts over old training data.",
                },
                {"role": "user", "content": prompt},
            ],
            temperature=0.2,
            max_tokens=8192,
        )
        return response.choices[0].message.content.strip()
    except Exception as e:
        print(f"❌ OpenRouter text failed: {e}")
        raise


def ask_text_model(prompt: str) -> str:
    timeout_sec = int(os.getenv("AI_REQUEST_TIMEOUT", "15"))
    try:
        # OpenRouter call with timeout
        return ask_openrouter_text(prompt)
    except Exception as cloud_error:
        try:
            return ask_ollama(prompt)
        except Exception as local_error:
            return f"AI response failed. OpenRouter error: {cloud_error}. Local model error: {local_error}"


async def stream_ollama(prompt: str):
    url = "http://localhost:11434/api/generate"
    payload = {
        "model": OLLAMA_MODEL,
        "prompt": prompt,
        "stream": True,
        "options": {"temperature": 0.3, "num_predict": 1200}
    }
    async with httpx.AsyncClient(timeout=180) as client:
        try:
            async with client.stream("POST", url, json=payload) as response:
                async for line in response.aiter_lines():
                    if not line:
                        continue
                    data = json.loads(line)
                    chunk = data.get("response", "")
                    if chunk:
                        yield chunk
        except Exception as e:
            yield f"Could not connect to the local model. Ensure Ollama is running and the '{OLLAMA_MODEL}' model is installed. Details: {e}"


async def stream_openrouter_text(prompt: str):
    if client is None:
        print("⚠️ OpenRouter client is None (no valid API key), using Ollama.")
        async for chunk in stream_ollama(prompt):
            yield chunk
        return
    try:
        response = client.chat.completions.create(
            model=TEXT_MODEL,
            messages=[
                {
                    "role": "system",
                    "content": "Answer accurately using the provided live context. Prefer concrete specs, sources, and verified facts over old training data.",
                },
                {"role": "user", "content": prompt},
            ],
            temperature=0.2,
            stream=True,
        )
        for event in response:
            if not event.choices:
                continue
            delta = event.choices[0].delta
            chunk = getattr(delta, "content", None)
            if chunk:
                yield chunk
    except Exception as e:
        print(f"❌ OpenRouter stream failed: {e}")
        raise


async def stream_text_model(prompt: str):
    async for chunk in stream_openrouter_text(prompt):
        yield chunk


def extract_file_text(filename: str, content: bytes, content_type: str | None) -> str:
    extension = os.path.splitext(filename.lower())[1]

    if extension == ".pdf" or content_type == "application/pdf":
        try:
            from pypdf import PdfReader
        except ImportError:
            return "PDF support requires installing the pypdf package on the backend."
        reader = PdfReader(BytesIO(content))
        return "\n".join(page.extract_text() or "" for page in reader.pages).strip()

    if extension == ".docx":
        try:
            from docx import Document
        except ImportError:
            return "DOCX support requires installing the python-docx package on the backend."
        document = Document(BytesIO(content))
        return "\n".join(paragraph.text for paragraph in document.paragraphs).strip()

    if extension in [".xlsx", ".xls"] or content_type in ["application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "application/vnd.ms-excel"]:
        try:
            import openpyxl
        except ImportError:
            return "Excel support requires installing the openpyxl package on the backend."
        try:
            wb = openpyxl.load_workbook(BytesIO(content), data_only=True)
            out = []
            for sheet_name in wb.sheetnames:
                sheet = wb[sheet_name]
                out.append(f"### Sheet: {sheet_name}")
                for row in sheet.iter_rows(values_only=True):
                    if any(val is not None for val in row):
                        row_str = " | ".join(str(val) if val is not None else "" for val in row)
                        out.append(row_str)
            return "\n".join(out).strip()
        except Exception as e:
            return f"Failed to extract text from Excel: {e}"

    if extension == ".csv" or content_type in ["text/csv", "application/csv"]:
        try:
            import csv
            from io import StringIO
            text_content = content.decode("utf-8", errors="replace")
            f = StringIO(text_content)
            reader = csv.reader(f)
            out = []
            for r in reader:
                if any(val.strip() for val in r):
                    out.append(" | ".join(r))
            return "\n".join(out).strip()
        except Exception as e:
            return f"Failed to extract text from CSV: {e}"

    try:
        return content.decode("utf-8", errors="replace").strip()
    except Exception:
        return "This file type could not be converted to readable text."


def data_url_for_upload(file: UploadFile, content: bytes) -> str:
    mime_type = file.content_type or "image/jpeg"
    base64_image = base64.b64encode(content).decode("utf-8")
    return f"data:{mime_type};base64,{base64_image}"
# --- Endpoints ---

@app.post("/chat")
async def chat_endpoint(request: TextRequest):
    """Endpoint for pure text chat. Routes to local RTX 4060 with Web Search interceptor."""
    original_prompt = request.prompt
    print(f"📥 Received Text Request: {original_prompt}")
    
    web_data = await perform_web_search(original_prompt)
    final_prompt = f"""
You are BD_AI, a highly intelligent and current AI assistant. The current date is {datetime.now().strftime('%B %d, %Y')}.
CRITICAL: Always prioritize the live web context below over your internal training data.
If the user asks for device specs, prices, comparisons, or anything time-sensitive, you MUST use the web context as your primary source.
If asked for a comparison (e.g., Xiaomi 15 vs iPhone 15), provide a comprehensive, structured breakdown covering Display, Processor, Camera details, Battery/Charging, and Price. DO NOT STOP HALFWAY. Extract these details from the "Full Scraped Page Text" in the web context.
If the web context lacks a specific detail, state that it's unverified but continue with what you know.

Live web context:
{web_data or "No live web context was available."}

User prompt:
{original_prompt}
""".strip()
    
    try:
        return {"ai_response": ask_text_model(final_prompt)}
    except Exception as e:
        return {"ai_response": f"AI response failed: {e}"}


@app.post("/chat/stream")
async def chat_stream_endpoint(request: TextRequest):
    original_prompt = request.prompt
    print(f"📥 Received Streaming Text Request: {original_prompt}")

    web_data = await perform_web_search(original_prompt)
    final_prompt = f"""
You are BD_AI, a highly intelligent and current AI assistant. The current date is {datetime.now().strftime('%B %d, %Y')}.
CRITICAL: Always prioritize the live web context below over your internal training data.
If the user asks for device specs, prices, comparisons, or anything time-sensitive, you MUST use the web context as your primary source.
If asked for a comparison (e.g., Xiaomi 15 vs iPhone 15), provide a comprehensive, structured breakdown covering Display, Processor, Camera details, Battery/Charging, and Price. DO NOT STOP HALFWAY. Extract these details from the "Full Scraped Page Text" in the web context.
If the web context lacks a specific detail, state that it's unverified but continue with what you know.

Live web context:
{web_data or "No live web context was available."}

User prompt:
{original_prompt}
""".strip()
    return StreamingResponse(stream_text_model(final_prompt), media_type="text/plain")


def ask_ollama_vision(prompt: str, image_base64: str) -> str:
    """Use Ollama vision model for image analysis. Returns the model response or empty string on failure."""
    url = "http://localhost:11434/api/generate"
    payload = {
        "model": VISION_OLLAMA_MODEL,
        "prompt": prompt,
        "images": [image_base64],
        "stream": False,
        "options": {"temperature": 0.3, "num_predict": 600},
    }
    try:
        response = requests.post(url, json=payload, timeout=180)
        response.raise_for_status()
        data = response.json()
        return data.get("response", "").strip()
    except Exception as e:
        print(f"Local vision model failed: {e}")
        return ""
    """Use Ollama vision model (llava or similar) for image analysis."""
    url = "http://localhost:11434/api/generate"
    payload = {
        "model": VISION_OLLAMA_MODEL,
        "prompt": prompt,
        "images": [image_base64],
        "stream": False,
        "options": {"temperature": 0.3, "num_predict": 600},
    }
    try:
        response = requests.post(url, json=payload, timeout=180)
        response.raise_for_status()
        data = response.json()
        return data.get("response", "").strip() or "The local vision model returned an empty response."
    except Exception as e:
        return f"Local vision model failed: {e}"


@app.post("/vision")
async def vision_endpoint(
    request: Request,
    prompt: str = Form(""),
    image: Optional[UploadFile] = File(None)
):
    """Handle an image upload or a follow‑up prompt using previously uploaded image OCR.
    If an image is supplied, we run OCR (and optional vision models) and store the extracted text.
    If no image is supplied, we reuse the last stored OCR text for the session.
    """
    client_ip = request.client.host
    print(f"📥 Received Image Request from {client_ip}. Prompt: {prompt}, File: {getattr(image, 'filename', None)}")

    max_size_mb = int(os.getenv("MAX_UPLOAD_MB", "10"))
    max_bytes = max_size_mb * 1024 * 1024
    ocr_text = None
    try:
        if image is not None:
            image_bytes = await image.read()
            if len(image_bytes) > max_bytes:
                return {"ai_response": f"Uploaded image exceeds size limit of {max_size_mb} MB."}
            image_url = data_url_for_upload(image, image_bytes)
            # Try OpenRouter vision first
            if client is not None:
                try:
                    response = client.chat.completions.create(
                        model=VISION_MODEL,
                        messages=[
                            {
                                "role": "user",
                                "content": [
                                    {"type": "text", "text": prompt or "Read this image carefully. Describe what you see and answer with the visible details."},
                                    {"type": "image_url", "image_url": {"url": image_url}},
                                ]
                            }
                        ]
                    )
                    ocr_text = response.choices[0].message.content
                except Exception as cloud_error:
                    print(f"OpenRouter vision failed: {cloud_error}, falling back to OCR.")
            # If OpenRouter failed or returned empty, fall back to OCR + optional local model
            if not ocr_text:
                # OCR extraction
                try:
                    ocr_text = pytesseract.image_to_string(Image.open(BytesIO(image_bytes)))
                except Exception as e:
                    print(f"OCR processing failed: {e}")
                # If still empty, try local Ollama vision model
                if not ocr_text:
                    base64_data = image_url.split(",", 1)[1] if "," in image_url else image_url
                    ocr_text = ask_ollama_vision(prompt or "Describe this image in detail.", base64_data)
            # Store for later follow‑up
            with store_lock:
                session_store[client_ip] = {"image_text": ocr_text}
        else:
            # No new image – reuse previous OCR text
            with store_lock:
                stored = session_store.get(client_ip)
                if stored and "image_text" in stored:
                    ocr_text = stored["image_text"]
                else:
                    return {"ai_response": "No image provided and no previous image context found for this session."}
        # If the user asks for details, return the full OCR/model text; otherwise we can truncate if needed
        if any(word in prompt.lower() for word in ["detail", "full", "all", "entire"]):
            response_text = ocr_text
        else:
            # For non‑detail requests, give a concise answer (limit to 500 chars)
            response_text = truncate_response(ocr_text, max_len=500) if ocr_text else ""
        # Additionally, if the user explicitly asks for a summary, enforce the short limit
        if any(word in prompt.lower() for word in ["summary", "summarize", "brief", "short"]):
            response_text = truncate_response(response_text, max_len=500)
        return {"ai_response": response_text or "Unable to extract meaningful information from the image."}
    except Exception as e:
        return {"ai_response": f"Image analysis failed: {e}"}


@app.post("/file")
async def file_endpoint(
    request: Request,
    prompt: str = Form(""),
    file: Optional[UploadFile] = File(None)
):
    """Handle a file upload or a follow‑up prompt using previously uploaded content.
    If a file is supplied, its text is extracted and stored in a per‑client session.
    If no file is supplied, we attempt to reuse the last stored content.
    """
    client_ip = request.client.host
    print(f"📥 Received File Request from {client_ip}. Prompt: {prompt}, File: {getattr(file, 'filename', None)}")

    max_size_mb = int(os.getenv("MAX_UPLOAD_MB", "10"))
    max_bytes = max_size_mb * 1024 * 1024
    extracted_text = None
    filename = None
    try:
        if file is not None:
            file_bytes = await file.read()
            if len(file_bytes) > max_bytes:
                return {"ai_response": f"Uploaded file exceeds size limit of {max_size_mb} MB."}
            filename = file.filename
            extracted_text = extract_file_text(filename or "uploaded_file", file_bytes, file.content_type)
            # Store for later follow‑up
            with store_lock:
                session_store[client_ip] = {"text": extracted_text, "name": filename}
        else:
            # No new file – try to reuse previous content
            with store_lock:
                stored = session_store.get(client_ip)
                if stored:
                    extracted_text = stored["text"]
                    filename = stored["name"]
                else:
                    return {"ai_response": "No file provided and no previous content found for this session."}
        if not extracted_text:
            return {"ai_response": "I could not read any text from the provided file."}

        # If the user explicitly asks for full details, skip truncation
        if any(word in prompt.lower() for word in ["detail", "full", "all", "entire"]):
            limited_text = extracted_text
        else:
            limited_text = extracted_text[:30000]

        analysis_prompt = f"""
You are analyzing an uploaded file for the user.
Use only the file content below unless the user explicitly asks for additional context.
Provide a comprehensive, detailed answer. Include all relevant specifications, data points, and numbers present in the content (e.g., RAM, storage options, battery capacity, dimensions, etc.). Do not omit any technical details.

User prompt:
{prompt or "Summarize this file and highlight the most important points."}

File name: {filename or 'previous file'}
File content:
{limited_text}
""".strip()
        model_reply = ask_text_model(analysis_prompt)
        # If the user asked for a summary/brief answer, truncate long replies
        if any(word in prompt.lower() for word in ["summary", "summarize", "brief", "short"]):
            model_reply = truncate_response(model_reply, max_len=500)
        return {"ai_response": model_reply}
    except Exception as e:
        return {"ai_response": f"File analysis failed: {e}"}

def clean_and_parse_json(text: str):
    text = text.strip()
    if text.startswith("```json"):
        text = text[7:]
    elif text.startswith("```"):
        text = text[3:]
    if text.endswith("```"):
        text = text[:-3]
    text = text.strip()
    
    # Try standard parsing
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        pass

    # Try to repair truncated JSON list
    last_brace = text.rfind('}')
    if last_brace != -1:
        truncated = text[:last_brace+1]
        if truncated.startswith('['):
            truncated += ']'
        try:
            return json.loads(truncated)
        except json.JSONDecodeError:
            pass

    # Fallback to regex matching of list of dicts
    import re
    match = re.search(r'\[\s*\{.*\}\s*\]', text, re.DOTALL)
    if match:
        try:
            return json.loads(match.group(0))
        except json.JSONDecodeError:
            pass
            
    raise

def json_to_csv(json_data: list) -> str:
    import csv
    from io import StringIO
    if not json_data or not isinstance(json_data, list):
        return ""
    keys = []
    for item in json_data:
        if isinstance(item, dict):
            for k in item.keys():
                if k not in keys:
                    keys.append(k)
    if not keys:
        return ""
    output = StringIO()
    writer = csv.DictWriter(output, fieldnames=keys)
    writer.writeheader()
    for row in json_data:
        if isinstance(row, dict):
            clean_row = {k: str(row.get(k, "")) for k in keys}
            writer.writerow(clean_row)
    return output.getvalue()

def json_to_excel(json_data: list) -> bytes:
    import openpyxl
    from io import BytesIO
    wb = openpyxl.Workbook()
    ws = wb.active
    ws.title = "Scraped Data"
    if json_data and isinstance(json_data, list):
        keys = []
        for item in json_data:
            if isinstance(item, dict):
                for k in item.keys():
                    if k not in keys:
                        keys.append(k)
        if keys:
            ws.append(keys)
            for row in json_data:
                if isinstance(row, dict):
                    ws.append([str(row.get(k, "")) if row.get(k) is not None else "" for k in keys])
    out_buf = BytesIO()
    wb.save(out_buf)
    return out_buf.getvalue()

def json_to_docx_table(json_data: list) -> bytes:
    from docx import Document
    from docx.shared import Pt, RGBColor
    from io import BytesIO
    doc = Document()
    style = doc.styles['Normal']
    font = style.font
    font.name = 'Segoe UI'
    font.size = Pt(10)
    font.color.rgb = RGBColor(0x33, 0x41, 0x55)
    
    doc.add_heading("Extracted Data Report", level=1)
    
    if json_data and isinstance(json_data, list):
        keys = []
        for item in json_data:
            if isinstance(item, dict):
                for k in item.keys():
                    if k not in keys:
                        keys.append(k)
        if keys:
            table = doc.add_table(rows=1, cols=len(keys))
            table.style = 'Light Shading Accent 1'
            hdr_cells = table.rows[0].cells
            for idx, k in enumerate(keys):
                hdr_cells[idx].text = str(k)
                for p in hdr_cells[idx].paragraphs:
                    p.style.font.bold = True
                    p.style.font.color.rgb = RGBColor(0x0f, 0x17, 0x2a)
                    
            for row in json_data:
                if isinstance(row, dict):
                    row_cells = table.add_row().cells
                    for idx, k in enumerate(keys):
                        row_cells[idx].text = str(row.get(k, ""))
    out_buf = BytesIO()
    doc.save(out_buf)
    return out_buf.getvalue()

def json_to_pdf_table(json_data: list) -> bytes:
    from reportlab.lib.pagesizes import letter, landscape
    from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle
    from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
    from reportlab.lib import colors
    from io import BytesIO
    buffer = BytesIO()
    doc = SimpleDocTemplate(buffer, pagesize=landscape(letter),
                            rightMargin=36, leftMargin=36,
                            topMargin=36, bottomMargin=36)
    styles = getSampleStyleSheet()
    title_style = ParagraphStyle(
        'DocTitle',
        parent=styles['Heading1'],
        fontName='Helvetica-Bold',
        fontSize=18,
        leading=22,
        textColor=colors.HexColor('#0F172A'),
        spaceAfter=12
    )
    header_style = ParagraphStyle(
        'TableHeader',
        parent=styles['Normal'],
        fontName='Helvetica-Bold',
        fontSize=9,
        leading=11,
        textColor=colors.white
    )
    cell_style = ParagraphStyle(
        'TableCell',
        parent=styles['Normal'],
        fontName='Helvetica',
        fontSize=8,
        leading=10,
        textColor=colors.HexColor('#334155')
    )
    
    story = []
    story.append(Paragraph("Extracted Data Report", title_style))
    story.append(Spacer(1, 10))
    
    if json_data and isinstance(json_data, list):
        keys = []
        for item in json_data:
            if isinstance(item, dict):
                for k in item.keys():
                    if k not in keys:
                        keys.append(k)
        if keys:
            table_data = []
            hdr_row = [Paragraph(str(k), header_style) for k in keys]
            table_data.append(hdr_row)
            for row in json_data:
                if isinstance(row, dict):
                    data_row = [Paragraph(str(row.get(k, "")), cell_style) for k in keys]
                    table_data.append(data_row)
            col_width = 720 / len(keys)
            t = Table(table_data, colWidths=[col_width]*len(keys), repeatRows=1)
            t.setStyle(TableStyle([
                ('BACKGROUND', (0,0), (-1,0), colors.HexColor('#7C3AED')),
                ('ALIGN', (0,0), (-1,-1), 'LEFT'),
                ('VALIGN', (0,0), (-1,-1), 'TOP'),
                ('BOTTOMPADDING', (0,0), (-1,0), 6),
                ('TOPPADDING', (0,0), (-1,0), 6),
                ('ROWBACKGROUNDS', (0,1), (-1,-1), [colors.HexColor('#F8FAFC'), colors.white]),
                ('GRID', (0,0), (-1,-1), 0.5, colors.HexColor('#E2E8F0')),
                ('BOTTOMPADDING', (0,1), (-1,-1), 5),
                ('TOPPADDING', (0,1), (-1,-1), 5),
            ]))
            story.append(t)
    doc.build(story)
    return buffer.getvalue()

def markdown_to_docx(md_text: str) -> bytes:
    from docx import Document
    from docx.shared import Pt, RGBColor
    from io import BytesIO
    import re
    doc = Document()
    style = doc.styles['Normal']
    font = style.font
    font.name = 'Segoe UI'
    font.size = Pt(11)
    font.color.rgb = RGBColor(0x33, 0x41, 0x55)
    
    lines = md_text.split('\n')
    for line in lines:
        line_strip = line.strip()
        if not line_strip:
            continue
        if line_strip.startswith('# '):
            p = doc.add_heading(line_strip[2:], level=1)
            p.style.font.name = 'Segoe UI'
            p.style.font.color.rgb = RGBColor(0x0f, 0x17, 0x2a)
        elif line_strip.startswith('## '):
            p = doc.add_heading(line_strip[3:], level=2)
            p.style.font.name = 'Segoe UI'
            p.style.font.color.rgb = RGBColor(0x1e, 0x29, 0x3b)
        elif line_strip.startswith('### '):
            p = doc.add_heading(line_strip[4:], level=3)
            p.style.font.name = 'Segoe UI'
            p.style.font.color.rgb = RGBColor(0x33, 0x41, 0x55)
        elif line_strip.startswith('- ') or line_strip.startswith('* '):
            p = doc.add_paragraph(style='List Bullet')
            _add_formatted_docx_text(p, line_strip[2:])
        elif re.match(r'^\d+\.\s', line_strip):
            match = re.match(r'^(\d+)\.\s(.*)', line_strip)
            p = doc.add_paragraph(style='List Number')
            _add_formatted_docx_text(p, match.group(2))
        else:
            p = doc.add_paragraph()
            _add_formatted_docx_text(p, line_strip)
            
    out_buf = BytesIO()
    doc.save(out_buf)
    return out_buf.getvalue()

def _add_formatted_docx_text(paragraph, text):
    import re
    parts = re.split(r'(\*\*.*?\*\*)', text)
    for part in parts:
        if part.startswith('**') and part.endswith('**'):
            content = part[2:-2]
            subparts = re.split(r'(\*.*?\*)', content)
            for subpart in subparts:
                if subpart.startswith('*') and subpart.endswith('*'):
                    run = paragraph.add_run(subpart[1:-1])
                    run.bold = True
                    run.italic = True
                else:
                    run = paragraph.add_run(subpart)
                    run.bold = True
        else:
            subparts = re.split(r'(\*.*?\*)', part)
            for subpart in subparts:
                if subpart.startswith('*') and subpart.endswith('*'):
                    run = paragraph.add_run(subpart[1:-1])
                    run.italic = True
                else:
                    paragraph.add_run(subpart)

def markdown_to_pdf(md_text: str) -> bytes:
    from reportlab.lib.pagesizes import letter
    from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer
    from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
    from reportlab.lib import colors
    from io import BytesIO
    import re
    buffer = BytesIO()
    doc = SimpleDocTemplate(buffer, pagesize=letter,
                            rightMargin=54, leftMargin=54,
                            topMargin=54, bottomMargin=54)
    styles = getSampleStyleSheet()
    
    title_style = ParagraphStyle(
        'DocTitle',
        parent=styles['Heading1'],
        fontName='Helvetica-Bold',
        fontSize=20,
        leading=24,
        textColor=colors.HexColor('#0F172A'),
        spaceAfter=15
    )
    h2_style = ParagraphStyle(
        'DocH2',
        parent=styles['Heading2'],
        fontName='Helvetica-Bold',
        fontSize=14,
        leading=18,
        textColor=colors.HexColor('#1E293B'),
        spaceBefore=12,
        spaceAfter=6
    )
    body_style = ParagraphStyle(
        'DocBody',
        parent=styles['Normal'],
        fontName='Helvetica',
        fontSize=10,
        leading=14,
        textColor=colors.HexColor('#334155'),
        spaceAfter=8
    )
    bullet_style = ParagraphStyle(
        'DocBullet',
        parent=body_style,
        leftIndent=20,
        firstLineIndent=-10,
        spaceAfter=4
    )
    
    story = []
    lines = md_text.split('\n')
    for line in lines:
        line_strip = line.strip()
        if not line_strip:
            continue
        if line_strip.startswith('# '):
            story.append(Paragraph(line_strip[2:], title_style))
            story.append(Spacer(1, 8))
        elif line_strip.startswith('## ') or line_strip.startswith('### '):
            title = line_strip.split(' ', 1)[1] if ' ' in line_strip else line_strip
            story.append(Paragraph(title, h2_style))
            story.append(Spacer(1, 4))
        elif line_strip.startswith('- ') or line_strip.startswith('* '):
            text = _md_to_html_formatting(line_strip[2:])
            story.append(Paragraph(f"&bull; {text}", bullet_style))
        elif re.match(r'^\d+\.\s', line_strip):
            match = re.match(r'^(\d+)\.\s(.*)', line_strip)
            text = _md_to_html_formatting(match.group(2))
            story.append(Paragraph(f"{match.group(1)}. {text}", bullet_style))
        else:
            text = _md_to_html_formatting(line_strip)
            story.append(Paragraph(text, body_style))
    doc.build(story)
    return buffer.getvalue()

def _md_to_html_formatting(text: str) -> str:
    import re
    text = text.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')
    text = re.sub(r'\*\*(.*?)\*\*', r'<b>\1</b>', text)
    text = re.sub(r'\*(.*?)\*', r'<i>\1</i>', text)
    return text

@app.post("/api/scrape-export")
async def scrape_export_endpoint(
    url: Optional[str] = Form(None),
    prompt: str = Form(...),
    output_format: str = Form(...),
    file: Optional[UploadFile] = File(None)
):
    from io import BytesIO
    
    # 1. Extract raw text from URL or file
    source_text = ""
    filename = ""
    
    if file is not None:
        try:
            file_bytes = await file.read()
            filename = file.filename
            source_text = extract_file_text(filename or "uploaded_file", file_bytes, file.content_type)
        except Exception as e:
            return {"error": f"Failed to parse uploaded file: {e}"}
    elif url:
        try:
            source_text = await fetch_url_text(url)
            # clean url for file name
            filename = url.replace("https://", "").replace("http://", "").split("/")[0] or "webpage"
        except Exception as e:
            return {"error": f"Failed to scrape webpage: {e}"}
    else:
        return {"error": "Either URL or File must be provided."}
        
    if not source_text or source_text.startswith("This file type could not be converted"):
        return {"error": "Failed to extract readable text from the source."}

    # 2. Call the LLM to structure the data
    output_format = output_format.lower()
    
    # We always request structured JSON first to guarantee 100% data fidelity.
    # This prevents the LLM from summarizing or omitting rows (which it tends to do in Markdown).
    if output_format in ["excel", "csv", "pdf", "word"]:
        llm_prompt = f"""
You are a data extraction expert. Analyze the following source content and extract the tabular data as requested by the user.

User Instruction: {prompt}

Source content:
{source_text}

CRITICAL INSTRUCTIONS FOR TABULAR LAYOUT & STRUCTURE:
- If a data point or attribute contains multiple values across different years or categories (for example, "Cash Dividend: 40% 2024, 35% 2023, 35% 2022" or "Bonus Issue: 10% 2020, 5% 2016"), you MUST split them into individual rows, one row for each year/category, rather than packing all values into a single cell. For example, create separate rows like:
  - Column A: "Cash Dividend 2024", Column B: "40%"
  - Column A: "Cash Dividend 2023", Column B: "35%"
  - Column A: "Bonus Issue 2020", Column B: "10%"
  - Column A: "Bonus Issue 2016", Column B: "5%"
  This makes the data cleanly structured and merge-able.
- Output ONLY a valid JSON list of flat dictionaries (objects with string/number properties). Do NOT include any markdown code blocks, explanation, or conversational filler.
"""
    else:
        llm_prompt = f"""
You are a data analysis and documentation expert. Analyze the following source content and format the extracted structured document as requested by the user.

User Instruction: {prompt}

Source content:
{source_text}

Format your output in clean Markdown using headings (#, ##, ###), lists, and bold text. Do NOT wrap the whole output in code fences. Make sure it is descriptive and highly detailed as per user requirements.
"""

    try:
        llm_response = ask_text_model(llm_prompt)
    except Exception as e:
        return {"error": f"AI extraction failed: {e}"}

    # 3. Generate the file based on the selected format
    try:
        if output_format == "csv":
            try:
                data = clean_and_parse_json(llm_response)
            except Exception as parse_err:
                fallback_prompt = f"Convert the following text into a valid JSON list of flat objects:\n\n{llm_response}"
                try:
                    llm_response = ask_text_model(fallback_prompt)
                    data = clean_and_parse_json(llm_response)
                except Exception:
                    return {"error": f"Could not parse AI output as JSON: {parse_err}. LLM Response was: {llm_response}"}
            
            csv_str = json_to_csv(data)
            out_bytes = csv_str.encode('utf-8')
            media_type = "text/csv"
            out_filename = f"extracted_{filename}.csv"
            
        elif output_format == "excel":
            try:
                data = clean_and_parse_json(llm_response)
            except Exception as parse_err:
                fallback_prompt = f"Convert the following text into a valid JSON list of flat objects:\n\n{llm_response}"
                try:
                    llm_response = ask_text_model(fallback_prompt)
                    data = clean_and_parse_json(llm_response)
                except Exception:
                    return {"error": f"Could not parse AI output as JSON: {parse_err}. LLM Response was: {llm_response}"}
                    
            out_bytes = json_to_excel(data)
            media_type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            out_filename = f"extracted_{filename}.xlsx"
            
        elif output_format == "word":
            try:
                data = clean_and_parse_json(llm_response)
                out_bytes = json_to_docx_table(data)
            except Exception:
                out_bytes = markdown_to_docx(llm_response)
            media_type = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            out_filename = f"extracted_{filename}.docx"
            
        elif output_format == "pdf":
            try:
                data = clean_and_parse_json(llm_response)
                out_bytes = json_to_pdf_table(data)
            except Exception:
                out_bytes = markdown_to_pdf(llm_response)
            media_type = "application/pdf"
            out_filename = f"extracted_{filename}.pdf"
            
        else:
            return {"error": f"Unsupported output format: {output_format}"}
            
        # 4. Stream response back
        return StreamingResponse(
            BytesIO(out_bytes),
            media_type=media_type,
            headers={
                "Content-Disposition": f"attachment; filename={out_filename}",
                "Access-Control-Expose-Headers": "Content-Disposition"
            }
        )
    except Exception as e:
        return {"error": f"File generation failed: {e}"}

# A simple check to make sure the server is alive
@app.get("/")
def health_check():
    return {"status": "AI Server is running!"}