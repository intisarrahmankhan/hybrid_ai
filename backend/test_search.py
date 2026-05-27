import os
import requests
from dotenv import load_dotenv

# Load environment variables
load_dotenv()

GOOGLE_API_KEY = os.getenv("GOOGLE_API_KEY", "")
GOOGLE_CX_ID = os.getenv("GOOGLE_CX_ID", "")

url = "https://www.googleapis.com/customsearch/v1"
params = {
    "q": "Xiaomi 15 specs",
    "key": GOOGLE_API_KEY,
    "cx": GOOGLE_CX_ID,
}

print("Starting Google Search test...")
response = requests.get(url, params=params)
print(f"Status Code: {response.status_code}")
print(response.json())