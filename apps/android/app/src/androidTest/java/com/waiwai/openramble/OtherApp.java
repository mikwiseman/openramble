package com.waiwai.openramble;

import android.app.Activity;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaRecorder;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;

/**
 * Takes the microphone as a call over the internet does, for {@code --ei seconds}. It runs apart from Ramble, where the
 * words of Kotlin are missing, so it is written in Java.
 */
public final class OtherApp extends Activity {
    private AudioRecord record;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        record = new AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 16_000,
                AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, 32_000);
        record.startRecording();
        new Handler(Looper.getMainLooper()).postDelayed(this::finish, getIntent().getIntExtra("seconds", 5) * 1_000L);
    }

    @Override
    protected void onDestroy() {
        record.release();
        super.onDestroy();
    }
}
