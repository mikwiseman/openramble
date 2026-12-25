package com.waiwai.openramble.system;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

public class CursorSpacingTest {
    @org.junit.Test
    public void insertionAndUndo() throws IOException {
        int count = 0;
        for (String line : Files.readAllLines(Path.of("../../ios/OpenRambleTests/CursorCases.txt"))) {
            if (line.startsWith("#")) continue;
            String[] c = line.split("\\|", -1);
            if (c.length != 6) throw new AssertionError("Bad cursor case");
            String left = c[1].equals("∅") ? null : c[1];
            String right = c[3].equals("∅") ? null : c[3];
            String edge = left == null || left.isEmpty() ? left : left.substring(left.length() - 1);
            String inserted = c[0].startsWith("take ") ? left : "";
            String payload = CursorSpacing.joined(CursorSpacing.quoteContext(edge, inserted),
                    right == null || right.isEmpty() ? right : right.substring(0, 1), c[2]);
            if (!payload.equals(c[4])) throw new AssertionError(c[0]);
            String before = left == null ? "" : left, after = right == null ? "" : right;
            String committed = before + payload + after;
            int cursor = before.length() + payload.length();
            String slice = committed.substring(cursor - payload.length(), cursor);
            if (CursorSpacing.stands(payload, slice) != !payload.isEmpty()
                    || CursorSpacing.stands(payload, (slice + "#").substring(1))) throw new AssertionError(c[0]);
            String undo = committed.substring(0, cursor - payload.length()) + committed.substring(cursor);
            if (!undo.equals(before + after)) throw new AssertionError(c[0]);
            count++;
        }
        if (count < 60) throw new AssertionError("Incomplete cursor table");
    }
}
