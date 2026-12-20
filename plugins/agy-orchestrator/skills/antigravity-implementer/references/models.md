# Antigravity models: availability, benchmarks and routing

Reviewed on December 20, 2026. Models change every few weeks (Helium shipped on December 18
and Argon left personal plans at the end of November). Before relying on this table, check
`/agy models`: what your plan lists is what counts.

## Who gets what (official Antigravity docs)

| Model | Free / AI Plus | AI Pro | AI Ultra | Google's description |
|---|---|---|---|---|
| Gemini Helium | Yes (default) | Yes (default on trial) | Yes | Fast and efficient; frequent coding work and parallel subagents |
| Gemini Hydrogen | Yes | Yes | Yes | Fast everyday execution; default Orchestrator executor |
| Gemini Neon | No | Yes (paid) | Yes | Default on paid plans; deep reasoning; up to 512K context in Antigravity |
| Gemini Carbon | No | Yes (paid) | Yes | Thinks the most; hard multi-step problems |
| Orchestrator | No | Yes (paid) | Yes | A planner (Neon by default) plus an executor (Hydrogen by default) |
| Claude Sonnet 5.5 / Opus 5.5 (Thinking) | No | Yes (paid, not on trial) | Yes | Anthropic models served inside Antigravity, with a separate quota |
| Gemini Argon, Flash 3.x, 3.1 Pro | No | No | No | Enterprise only |

If you only see Helium (and maybe Hydrogen), your account is on Free, AI Plus or a Pro trial.
In that case the router sends everything to Helium, which is the better of the two according to Google.

## Benchmarks

Main source: Google DeepMind model cards. These are vendor-reported results, each card compares
against different models and some benchmark versions differ, so read them as guidance, not an
exact ranking. The Artificial Analysis (AA) index is independent and is the fairest cross-model comparison.

| Benchmark (what it measures) | Helium | Hydrogen | Neon | Carbon |
|---|---|---|---|---|
| AA Index (general, independent) | 55 (v5.1) | 50 (v5.1) | 61 (v5.0.1) | 59-60 (v5.0) |
| Terminal-Bench 4.x (terminal, agentic) | 60.0% | 57.0-59.7% | 65.2% | 65.2% (v4.0) |
| SWE-sweep, mini-SWE (fixing repos) | 9.1% | 5.3% | 12.8% | 9.6% |
| SWE-sweep in Antigravity CLI | 18.9% | 13.5% | 39.0% (own harness) | n/a |
| CursorBench 4.1 (coding in an IDE) | n/a | n/a | 65.4% | n/a |
| HLE-Diamond (reasoning) | 64.7% | 58.8% | 71.3% | n/a |
| RiemannBench (math) | n/a | n/a | 84.0% | 80.0% |
| GraphWalks 256K-1M (long context) | 86.8% | 58.5% | 95.2% | 96.2% |
| Agents' Last Exam v1.1 (agentic tasks) | 74.3% | 67.3-71.6% | 75.8% | 77.4% |
| AutomationBench (automation) | 52.0% (v1.5) | 44.0% (v1.5) | 56.3% | 53.9% |
| CWE-Bench (secure code) | n/a | n/a | 70.7% | 71.0% |
| SEC-bench Pro (security) | n/a | n/a | 90.5% | 88.2% |
| Chartography (multimodal) | n/a | 66.6% | 73.5% | 72.5% |
| Cost per AA index task | 3.80 USD (xhigh) | 3.16 USD | 6.44-7.52 USD | 7.76-8.80 USD |
| Time per AA index task | 10.8 min (xhigh) | 15.2 min | 21.5 min | 36.6 min |

Quick read:

- **Neon** is the strongest at coding inside Antigravity (CursorBench, SWE-sweep in its harness) and at reasoning (HLE, RiemannBench). The best implementer if your plan has it.
- **Carbon** ties or wins on long context, agentic tasks and security, but is the slowest and most expensive per task. Use it for hard debugging or research, not for volume.
- **Helium** is the best of the fast models: beats Hydrogen on almost everything, with fewer tokens and less time. Ideal for volume and questions.
- **Hydrogen** stays as a fallback when Helium is not listed.
- On Terminal-Bench, Claude Sonnet 5.5 (63.9%) beats Helium and Hydrogen, and Claude Opus 5.5 (65.8%) ties Neon. Since Claude is already the orchestrator, the plugin does not route to Antigravity's Claude models by default; force them with `--model`.

## Routing table (used by `agy_tools.py route <task>`)

| Task type | Examples | First choice | Then | Why |
|---|---|---|---|---|
| `question` | quick questions via /agy | Helium (Medium) | Hydrogen, Neon Low | Speed and cost |
| `mechanical` | tests, scaffolding, repetitive migrations | Helium (High) | Hydrogen, Neon | Volume; Helium high matches Hydrogen xhigh at lower cost |
| `implementation` | multi-file feature in an existing repo | Neon (High) | Carbon, Helium (XHigh) | Best on CursorBench and SWE-sweep |
| `debugging` | root cause, multi-step bugs | Carbon (High) | Neon, Helium (XHigh) | Google aims it at complex debugging; best on agentic tasks |
| `reasoning` | algorithms, math, science | Neon (XHigh) | Carbon, Helium | HLE-Diamond and RiemannBench |
| `long-context` | reading huge repos or docs | Carbon (High) | Neon, Helium | GraphWalks 96.2% |
| `security` | secure code, vulnerability review | Neon (High) | Carbon, Helium | Tied; Neon is faster |
| `frontend` | UI from mockups or screenshots | Neon (High) | Carbon, Helium | Multimodal plus code |
| `terminal` | scripts, Docker, CI | Neon (High) | Carbon, Helium | Terminal-Bench |

Fallback rule: the router walks the list in order and takes the first model that appears in
`agy models`. If none appears, it uses the first model agy lists. If `agy models` fails,
it passes no `--model` and agy uses its default.

## Sources

- Antigravity, "Choose a model": https://antigravity.google/docs/models/ (checked Dec 19, 2026)
- Google DeepMind, model cards: https://deepmind.google/models/model-cards/
  - Gemini Helium (Dec 18, 2026), Gemini 4 Neon (Nov 18, 2026), Gemini 4 Carbon (Nov 10, 2026), Gemini 4 Hydrogen (Nov 12, 2026)
- AgentsPulse, "Gemini Helium Benchmarks" (Dec 19, 2026), with Artificial Analysis v5.1 data: https://agentspulse.github.io/tutorials/gemini-helium-benchmarks/
- Pasquale Pillitteri, Argon vs Carbon vs Hydrogen vs Neon (Nov-Dec 2026), with Artificial Analysis v5.0.1 data: https://pasqualepillitteri.it/en/news/32764/which-gemini-4-argon-carbon-hydrogen-compared
- SmartScope, AI Pro model changes (Nov 25, verified Dec 10, 2026): https://smartscope.blog/en/blog/antigravity-ai-pro-supports-carbon-neon-argon-ends-2026/
