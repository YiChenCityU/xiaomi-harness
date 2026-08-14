---
name: xiaomi-harness
description: Control and inspect the user's real Xiaomi Android phone through the macOS Xiaomi Interconnectivity/小米互联服务 window. Use for phone-only tasks that require viewing the Xiaomi phone screen, OCR or compressed visual-model inspection, opening a visible app, tapping text or coordinates, scrolling, typing Chinese or English, Android back/home/recents navigation, screenshots, or verifying phone UI state.
---

# Xiaomi Harness

Use the installed `xiaomi-harness` command. It operates the user's real phone; prefer a Mac/web/API route when it can complete the task without the phone.

## Start safely

1. Run `xiaomi-harness doctor`.
2. Run `xiaomi-harness state`. Continue only when `state` is `ready`.
3. Use `xiaomi-harness ocr` for text targets. For icons, images, video content, spatial relationships, or any decision OCR cannot answer, skip another OCR pass: run `xiaomi-harness vision-screenshot`, then inspect the returned JPEG with the available image-input tool.
4. Act once, then verify with OCR, screenshot, `wait-text`, or an action's `--wait` result.

If the window is absent, ask the user to open 妙享桌面. If state is `connecting`, `blocked`, `locked`, or `protected`, stop ordinary interaction. `xiaomi-harness back` or `xiaomi-harness home` may leave the current page; never use `--force` merely to bypass uncertainty.

## Commands

```bash
xiaomi-harness windows
xiaomi-harness ocr
xiaomi-harness vision-screenshot
xiaomi-harness find-text "设置"
xiaomi-harness wait-text "设置" --timeout 8
xiaomi-harness tap-text "设置" --wait
xiaomi-harness tap 180 400 --wait
xiaomi-harness scroll up --wait
xiaomi-harness type "中文和 English" --wait
xiaomi-harness back
xiaomi-harness home
xiaomi-harness recents
xiaomi-harness open-app Chrome --wait
```

Coordinates are relative to the captured phone window's top-left. Re-run OCR before coordinate actions; never reuse coordinates after navigation or window changes. If multiple phone windows exist, select one with `--window-id ID`.

`vision-screenshot` creates a compressed JPEG for the current model rather than calling a separate API or requiring an API key. Read its JSON metadata. When the model identifies pixel `(imageX, imageY)`, tap `(imageX * tapScaleX, imageY * tapScaleY)`. Keep the visual task in the image prompt, inspect only what is needed, and delete the JPEG after the action is verified. Do not load the image when OCR already gives an unambiguous target.

Prefer the calibrated vertical `scroll` command over the generic `swipe`. Generic four-direction swipe is experimental in Xiaomi Interconnectivity and may be delivered as a tap. `open-app` only opens labels visible on the current Home page; report failure rather than blind-swiping.

Typing uses Xiaomi's asynchronous cross-device clipboard and defaults to a 3-second sync delay. If OCR shows old clipboard content, clear the field, increase `--sync-delay`, and retry once.

## Consent

Before sending messages, posting, following, liking, commenting, purchasing, paying, trading, transferring, deleting, changing settings, or any other outward-facing or hard-to-reverse action, describe the exact final action and obtain explicit user approval. Only after approval may `tap` or `tap-text` use `--confirm-risk`. Visual identification never replaces this approval. Do not infer approval from a general request to navigate or inspect.

Coordinate taps near recognized risky labels and the Return key are protected too. After approval, add `--confirm-risk`; otherwise stop before the final action.

Do not expose private content beyond what the task needs. Never type or submit passwords, passcodes, payment secrets, or one-time codes without the user controlling that step.
