---
name: b-generate-voice
description: Use this skill when the user wants to turn text into a spoken audio file. Triggers include "/b-generate-voice", "generate a voice saying X", "make an mp3 of this text", "read this out to a file", "text to speech", "tts this", "what voices are available", or any phrasing pairing text with generated speech. Everything after the trigger is the text to speak, with an optional voice, speed, pitch or volume. Uses edge-tts (Microsoft Edge's neural voices, default en-US-AriaNeural) through a local wireproxy tunnel, saves the MP3 in the system temp folder, and shows its full path so the user can move it or not. Never plays the audio by default; also use this skill when the user asks to hear a generated file ("play it", "play that again", "generate and play X", "stop playing").
version: 1.0.0
model: haiku
effort: low
allowed-tools:
  - PowerShell
---

# Generate a voice file

The bundled `voice.ps1` brings up the proxy, runs edge-tts, and prints the full path of the MP3. Run it from the PowerShell tool.

## Input

- **Text**: everything after the trigger. Fix misspellings, typos, and the small grammar slips that come with them before generating ("Today I'll fighthing" becomes "Today I'll be fighting"). Otherwise keep the user's wording: don't rephrase, translate, or change the tone, and leave names, slang, and deliberate spellings ("sooo", "gonna") alone. If the user says "as is", speak the text exactly as written; "as is" is an instruction, not part of the text. If the user points at an earlier message ("that reply"), use that message's text and leave out Markdown symbols. If there is no text, ask for it.
- **Text file** *(optional)*: when the user gives a path to a text file, pass it with `-TextFile` instead of `-Text`.
- **Voice** *(optional)*: default `en-US-AriaNeural`. For a description rather than a name ("a British man", "Japanese"), list the voices and pick a match. If the text is not in English and no voice was named, pick a voice for that language, since Aria only speaks English well.
- **Rate / volume / pitch** *(optional)*: signed values such as `-Rate '-10%'`, `-Volume '+20%'`, `-Pitch '-5Hz'`.

## Generate

Use a single-quoted here-string so quotes and `$` in the text stay literal:

```powershell
$text = @'
<text>
'@
& "$HOME\.claude\skills\b-generate-voice\voice.ps1" -Text $text -Voice 'en-US-AriaNeural'
```

For several files, make the calls one after another. Parallel runs share the same proxy port, and the first to finish closes it.

## List voices

`-Filter` matches any part of a row, such as a locale or a gender:

```powershell
& "$HOME\.claude\skills\b-generate-voice\voice.ps1" -ListVoices -Filter 'en-GB'
```

## Report

Show the full path the script printed, on its own line in a code block, plus the voice used. If you corrected the text, say what changed in one short line. Don't move, rename, or delete the file unless the user asks.

## Play

Never play the audio by default. Play it only when the user asks, either with the request ("generate and play: hello") or afterwards ("play it"). An instruction to play is not part of the text to speak.

Run this with `run_in_background`, so the user can keep typing while it plays:

```powershell
ffplay -nodisp -autoexit -loglevel error '<full path>'
```

- "Play it" means the last file generated in this conversation, unless the user names another. Don't generate it again.
- If the user moved the file, ask where it is now.
- For a volume request, add `-volume <0-100>`.
- To stop playback, stop that background task. Don't stop other `ffplay` processes.
- Asking once covers that one file. Later files stay silent unless the user asks again or says to always play them.

## When it fails

- Show the error and stop. Never call edge-tts without `--proxy`: that would send the request from the user's own connection.
- If the error says the tunnel is already running without an HTTP proxy, something else is using it. Don't stop that process. Ask the user whether to use a different profile from `~\.config\wireproxy` through `-ProxyConfig`.
