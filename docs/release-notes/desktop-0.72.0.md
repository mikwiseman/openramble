# Ramble 0.72.0 for Windows and Linux

Think aloud. A pause to find the word no longer ends your sentence.

These changes are new for Windows, where 0.71.0 was not released. Linux has had them since 0.71.0, so nothing changes there.

- In Russian, a thinking pause is heard once more on your computer, adding four tenths of a second at most: "Мы хотели. Поехать туда." comes out as "Мы хотели поехать туда."
- Music and videos on loudspeakers get quieter while you talk and come back when you stop, never in headphones or a call (Windows, and Linux with pactl). Settings, **Turn sound down while I talk**.
- Short answers follow your computer's languages ("два" instead of "dva"), and English words in Russian come out as typed: "digital", still "деплой".
- Dictionary names match more spoken forms, including glued prepositions ("Прорейкаст пока ни слова" becomes "Про Raycast пока ни слова"), and names with "ё" reach the voice model.
- Sums keep their numbers ("6 на 8, ой, 48."), while "Перенеси дела на 5, нет, 6." still becomes "Перенеси дела на 6."
- English text fixes "to day" ("How may I help you today?") and slips like "This accident was was not my fault."
- Window Ctrl shortcuts now work on non-Latin keyboard layouts such as Russian while keeping QWERTZ, AZERTY, AltGr, dead keys, and input methods intact, and browser keys like F5 and Ctrl+R stay out of the way.
- Better screen reader and keyboard support: clean status announcements, focus traps in dialogs, expanded states on menus and waiting words, clearer button labels, and focus stays put when the window redraws.
- **Delete all** also covers a dictation that is still being written: its words reach you, and nothing of it stays. A quiet whisper stays in the list, so that you can try it again.
- Turn on **Hebrew dictation** in Settings once you place the Hebrew model in the models folder, or practice Voice Lock with the built-in voice game in English or Russian.

On Wayland the dictation key does not work yet, and Home says so. Record in the window works there.
