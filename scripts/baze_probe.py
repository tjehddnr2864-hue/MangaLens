#!/usr/bin/env python3
"""0단계 확인용: Baze API의 추론 끄기, Gemini 전용 경로, Grok 연결을 실측한다.

실행: python3 scripts/baze_probe.py
키는 화면에 보이지 않게 입력받으며 파일에 저장하지 않는다. 짧은 요청 10건만 보낸다.
"""
import base64
import getpass
import json
import os
import pathlib
import time
import urllib.error
import urllib.request

BASE = os.environ.get("BAZE_BASE", "https://api.baze.co/v1/gateway")
ROOT = pathlib.Path(__file__).resolve().parent.parent
PROMPT = "다음 일본어 대사를 한국어로 번역하고 번역문만 출력하세요: 約束したじゃないか"
WANTED = ["gemini-3.8-flash", "gemini-helium", "gemini-3.5-flash-lite", "claude-haiku-5-5",
          "gpt-6-luna", "gpt-6-sol", "google/gemma-4-31B-it", "grok-4-1-fast"]


def call(key, path, body=None):
    request = urllib.request.Request(
        BASE + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json",
                 "anthropic-version": "2023-06-01", "User-Agent": "manga-probe/0.1"})
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            data = json.load(response)
        return data, None, round((time.monotonic() - started) * 1000)
    except urllib.error.HTTPError as error:
        return None, f"HTTP {error.code}: {error.read(400).decode(errors='replace')}", 0
    except (OSError, ValueError) as error:
        return None, str(error), 0


def chat(model, **extra):
    return "/chat/completions/", {"model": model, "max_tokens": 2000,
                                  "messages": [{"role": "user", "content": PROMPT}], **extra}


def gemini(model, config, image=None):
    parts = [{"text": PROMPT if image is None else "이미지의 말풍선 개수를 숫자로만 답하세요."}]
    if image:
        parts.insert(0, {"inlineData": {"mimeType": "image/png", "data": image}})
    return (f"/gemini/v1beta/models/{model}:generateContent",
            {"contents": [{"role": "user", "parts": parts}],
             "generationConfig": {"maxOutputTokens": 2000, **config}})


def summarize(data):
    """응답 형식 세 가지에서 답, 실제 모델, 토큰 수를 꺼낸다."""
    if "candidates" in data:
        usage = data.get("usageMetadata", {})
        parts = data["candidates"][0].get("content", {}).get("parts", [])
        text = "".join(p.get("text", "") for p in parts if not p.get("thought"))
        reasoning, tokens_in, tokens_out = (usage.get("thoughtsTokenCount", 0), usage.get("promptTokenCount"),
                                            usage.get("candidatesTokenCount"))
        model = data.get("modelVersion")
    elif "content" in data:
        usage = data.get("usage", {})
        text = "".join(b.get("text", "") for b in data["content"])
        thinking = sum(b.get("type") in ("thinking", "redacted_thinking") for b in data["content"])
        reasoning = f"사고 블록 {thinking}개"
        tokens_in, tokens_out, model = usage.get("input_tokens"), usage.get("output_tokens"), data.get("model")
    else:
        usage = data.get("usage") or {}
        text = data["choices"][0]["message"].get("content") or ""
        details = usage.get("completion_tokens_details") or {}
        reasoning = details.get("reasoning_tokens", "표시 없음")
        tokens_in, tokens_out, model = usage.get("prompt_tokens"), usage.get("completion_tokens"), data.get("model")
    billing = data.get("billing") or {}
    return {"답": text.strip()[:80], "응답 모델": model, "추론": reasoning, "입력 토큰": tokens_in,
            "출력 토큰": tokens_out, "비용 USD": billing.get("cost_usd"), "차감 크레딧": billing.get("deducted_credit")}


def main():
    key = os.environ.get("BAZE_API_KEY") or getpass.getpass("Baze API 키 (입력해도 보이지 않습니다): ").strip()
    report = {}

    data, error, _ = call(key, "/models/?type=llm")
    if error:
        raise SystemExit(f"모델 목록을 받지 못했습니다. {error}")
    cards = {card["id"]: card for card in data.get("data", [])}
    report["모델"] = {m: ({"사용 가능": True, "pricing": cards[m].get("pricing")} if m in cards else {"사용 가능": False})
                    for m in WANTED}
    print("\n[추천 모델 사용 가능 여부]")
    for model, info in report["모델"].items():
        print(f"  {'O' if info['사용 가능'] else 'X'} {model}")

    image = base64.b64encode((ROOT / "samples/mock/mock0.png").read_bytes()).decode()
    tests = {
        "GPT-6 Luna, reasoning_effort none": chat("gpt-6-luna", reasoning_effort="none"),
        "GPT-6 Sol, reasoning_effort none": chat("gpt-6-sol", reasoning_effort="none"),
        "Claude Haiku 5.5, 사고 끄기": ("/claude/v1/messages/", {
            "model": "claude-haiku-5-5", "max_tokens": 2000, "thinking": {"type": "disabled"},
            "messages": [{"role": "user", "content": PROMPT}]}),
        "Gemma 4, 기본값": chat("google/gemma-4-31B-it"),
        "Grok 4.1 Fast, 기본값": chat("grok-4-1-fast"),
        "Grok 4.1 Fast, reasoning_effort none": chat("grok-4-1-fast", reasoning_effort="none"),
        "Gemini Helium 전용 경로, minimal": gemini("gemini-helium", {"thinkingConfig": {"thinkingLevel": "minimal"}}),
        "Gemini 3.8 Flash 전용 경로, low": gemini("gemini-3.8-flash", {"thinkingConfig": {"thinkingLevel": "low"}}),
        "Helium 이미지, 해상도 LOW": gemini("gemini-helium", {
            "thinkingConfig": {"thinkingLevel": "minimal"}, "mediaResolution": "MEDIA_RESOLUTION_LOW"}, image),
        "Helium 이미지, 해상도 HIGH": gemini("gemini-helium", {
            "thinkingConfig": {"thinkingLevel": "minimal"}, "mediaResolution": "MEDIA_RESOLUTION_HIGH"}, image),
    }
    for name, (path, body) in tests.items():
        data, error, ms = call(key, path, body)
        try:
            result = {"오류": error} if error else {**summarize(data), "시간 ms": ms}
        except (KeyError, IndexError, TypeError) as problem:
            result = {"오류": f"예상과 다른 응답 형식: {problem!r}", "응답": json.dumps(data, ensure_ascii=False)[:400]}
        report[name] = result
        print(f"\n[{name}]")
        for label, value in result.items():
            print(f"  {label}: {value}")

    output = ROOT / "baze_probe_result.json"
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"\n결과를 {output.name}에 저장했습니다. API 키는 들어 있지 않습니다.")


if __name__ == "__main__":
    main()
