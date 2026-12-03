# Agent playbook: exporting WeChat voice messages

For an AI agent that can see and control the Mac's screen (for example Claude with computer use). The agent does the clicking; `wxvoice` does the recording and cutting.

These notes come from one real run: WeChat 4.2.0 on macOS 26.2, 20 messages. The quirks below were observed there and may differ in other versions.

## Before you start

1. Build the tool (`swift build -c release`) and run `wxvoice doctor`. Fix anything it reports.
2. Confirm with the person which chat and which messages (for example "everything I sent myself today").
3. Do not change the Mac's sound output device. `wxvoice` records WeChat directly, so no loopback device is needed. The messages will be audible while they play; tell the person.

## Steps

1. **List the messages first.** Scroll the chat from the first wanted message to the last and write down every voice bubble in order with the length WeChat shows (`44"`, `34"`, ...). This list is what you check the result against.
2. **Start the recorder in the background:** `wxvoice record <out-dir>`, with a new, empty folder. Keep reading its output.
3. **For each bubble, in order:** bring WeChat to the front, click the bubble, then wait for the recorder to print `clip N done: X s`. Check that X is within about 1 second of the bubble's label. If no line appears within the label length plus 10 seconds, the click did not start playback: click again.
4. **Stop the recorder** with an interrupt signal (`kill -INT <pid>`, the same as Ctrl-C). It cuts the files and prints a table.
5. **Check:** the number of clips equals the number of bubbles on your list, in the same order, and each length matches its label within about 1 second.

Never click the next bubble while one is playing: the current message can be cut short.

## WeChat quirks that cost time

- **WeChat must be the frontmost app** when you click and when you look. In the background it does not repaint, so screenshots show an old picture, and clicks may be refused. Bring it forward right before each click (`open -a WeChat`); the person may switch away at any moment.
- **An accessibility "press" does not play a voice message.** Only a real mouse press and release on the bubble does. If your click tool reports that it used an accessibility action, use a mouse-level action instead (a drag from a point to the same point worked).
- **The accessibility tree is still useful for checking.** Each voice row is exposed with a title like `Audio44"sec`. The element under your click point tells you which message you are about to play.
- **Taking a screenshot can scroll the chat by one row.** In the test run, every full screenshot of the window moved both lists down one row afterwards. A zoomed capture of a region did not. Read positions from a capture taken after the last scroll, and re-check before clicking.
- **Bubbles you sent are right-aligned and their width depends on length.** Click near the right end of the bubble (left of the avatar), where even a 3-second bubble has area.
- **Stay away from the chat info side panel.** It contains "Clear Chat History". If it is open, close it before clicking anywhere on the right side of the window.
- **The chat shows time markers for groups of messages only.** There is no per-message send time to read.

## If something goes wrong

- **A clip is shorter than its label:** something stopped playback (a second click, or the person clicked in WeChat). Play that message again at the end; the extra clip is easy to spot by its length. Then delete the short one.
- **More clips than bubbles:** WeChat made another sound during the session. Match clips to your list by length and order and drop the extras.
- **No audio at all:** run `wxvoice doctor`. The usual cause is the Screen & System Audio Recording permission, which only takes effect after the terminal app is restarted.

## What to tell the person at the end

The folder path, the number of files against the number of messages on your list, and any clip whose length did not match its label.

## More things learned the hard way

- **Mind the person's keyboard.** While WeChat is in front, anything the person types lands in the open chat's message box. Open the target chat before anything else, and never leave a group chat in front while they are working.
- **A full-screen app on another Space wins.** If the person is in a full-screen app, WeChat comes forward for about a second and then drops back, and clicks are refused. Ask them to switch to the desktop where WeChat is and leave it there for the run.
- **Re-read the sidebar before clicking a chat.** The chat list can shift by a row or two between a capture and the click; opening the wrong chat marks it as read.
