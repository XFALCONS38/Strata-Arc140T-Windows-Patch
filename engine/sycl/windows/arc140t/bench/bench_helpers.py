"""Helper-jobs benchmark against a running Strata server (OpenAI-style /v1/chat/completions, non-streaming).

  python bench_helpers.py --port 8097 --label base --suite lookup   -> speed + text hash on PDF / code / story prompts
  python bench_helpers.py --port 8097 --label pot  --suite stockpot -> time to read the prompt for chats that share a long system prompt
Results are appended as JSON lines to results.jsonl next to this file.  The prompts are built from files of this
repository (README.md, AGENTS.md, terminal/serve/hy4_kind.py, terminal/strata_control/qwen4_fit.py), so the text hashes in
results.jsonl reproduce only with those files as they are at this commit.  Greedy decoding (temperature 0) so runs can be
compared word for word: same text hash = same output."""
import argparse, hashlib, json, os, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.abspath(os.path.join(HERE, "..", "..", "..", "..", ".."))   # repository root: the prompts are built from its files


def read(rel, limit=None):
    with open(os.path.join(SRC, rel), encoding="utf-8", errors="replace") as f:
        t = f.read()
    return t[:limit] if limit else t


def system_prompt():
    # ~10K tokens, about the size of the Strata app's system prompt
    ref = read("README.md") + "\n\n" + read("AGENTS.md") + "\n\n" + read("terminal/serve/hy4_kind.py") + "\n\n" + \
          read("terminal/strata_control/qwen4_fit.py", 6000)
    return ("You are a careful technical assistant for the Strata project. Answer briefly and precisely. "
            "Reference material follows.\n\n" + ref)


def chat(port, messages, max_tokens, timeout=1800):
    body = {"model": "local", "messages": messages, "max_tokens": max_tokens, "temperature": 0, "top_k": 1,
            "reasoning_effort": "none", "stream": False}
    req = urllib.request.Request(f"http://127.0.0.1:{port}/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        out = json.loads(r.read())
    wall = time.time() - t0
    text = out["choices"][0]["message"].get("content") or ""
    t = out.get("timings") or {}
    u = out.get("usage") or {}
    pn, pms, cn = t.get("prompt_n"), t.get("prompt_ms"), t.get("cache_n")
    dn, dms = t.get("predicted_n"), t.get("predicted_ms")
    return {"wall_s": round(wall, 2), "prompt_tokens": u.get("prompt_tokens"), "prompt_read": pn,
            "prompt_cached": cn, "prompt_ms": round(pms, 1) if pms else None,
            "gen_tokens": dn or u.get("completion_tokens"),
            "tok_s": round(dn / (dms / 1000), 2) if dn and dms else None,
            "hash": hashlib.sha256(text.encode()).hexdigest()[:10], "head": text[:80].replace("\n", " ")}


def suite_lookup(port):
    doc = read("README.md", 12000)
    code = read("terminal/serve/hy4_kind.py", 6000)
    cases = [
        ("pdf_summary", [{"role": "user", "content": "Summarize this document in 8 bullet points, quoting its exact "
                                                       "terms where possible:\n\n" + doc}], 400),
        ("code_edit", [{"role": "user", "content": "Rewrite this Python file with one extra line at the top: "
                                                     "'# reviewed'. Output the complete file, unchanged otherwise.\n\n```python\n"
                                                     + code + "\n```"}], 700),
        ("story", [{"role": "user", "content": "Write a 250-word short story about a photographer in Turin."}], 380),
    ]
    rows = []
    for name, msgs, mx in cases:
        r = chat(port, msgs, mx)
        r["case"] = name
        rows.append(r)
        print(json.dumps(r), flush=True)
    return rows


def suite_stockpot(port, phase):
    s = system_prompt()
    qs = {"A": "In one sentence: what does Strata do?", "B": "In one sentence: which GPUs does it support?",
          "C": "Name one file mentioned in the reference."}
    rows = []
    for k in (["A", "B", "A"] if phase == "warm" else ["C"]):
        r = chat(port, [{"role": "system", "content": s}, {"role": "user", "content": qs[k]}], 40)
        r["case"] = f"{phase}_chat_{k}"
        rows.append(r)
        print(json.dumps(r), flush=True)
    return rows


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8097)
    ap.add_argument("--label", required=True)
    ap.add_argument("--suite", choices=["lookup", "stockpot"], required=True)
    ap.add_argument("--phase", default="warm", choices=["warm", "cold"])
    a = ap.parse_args()
    rows = suite_lookup(a.port) if a.suite == "lookup" else suite_stockpot(a.port, a.phase)
    with open(os.path.join(HERE, "results.jsonl"), "a", encoding="utf-8") as f:
        for r in rows:
            r.update(label=a.label, suite=a.suite, at=time.strftime("%Y-%m-%d %H:%M:%S"))
            f.write(json.dumps(r) + "\n")
