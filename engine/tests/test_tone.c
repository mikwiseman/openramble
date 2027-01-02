/* The parts of a take that were whispered, on computed sound. */
#undef NDEBUG /* the checks are asserts, and a Release build leaves those out */
#include "ore_tone.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define PI 3.14159265358979323846
enum { RATE = 16000, BLOCK = 1280 };
static float x[RATE*4];
static uint32_t seed=29419u;

static float noise(void) {
    seed=1664525u*seed+1013904223u;
    return (float)(seed>>8)/8388608-1;
}

static ore_tone *begin(size_t n) {
    size_t size=ore_tone_bytes(n);
    void *p=malloc(size);
    assert(p && ore_tone_start(p,size-1,n)==NULL);
    assert(ore_tone_start(p,size,n)==p);
    return p;
}

static ore_tone_result analyze(int n) {
    ore_tone *t=begin(n);
    ore_tone_result a;
    assert(ore_tone_push(t,x,n)==ORE_TONE_OK);
    assert(ore_tone_finish(t,NULL,0,NULL,&a,NULL)==ORE_TONE_OK);
    ore_tone_marks(NULL,0,NULL,&a,NULL);
    assert(ore_tone_frames(t)==(size_t)((n+159)/160));
    free(t);
    return a;
}

static void test_errors(void) {
    ore_tone *t=begin(16);
    ore_tone_result a, b[2];
    ore_tone_word w[2]={{0,1,1},{0,1,2}};
    ore_tone_frame f;
    ore_tone_span sp;
    assert(ore_tone_bytes(SIZE_MAX)==0 && !ore_tone_frames(NULL) && !ore_tone_spans(NULL));
    assert(ore_tone_speech_db(NULL)==0.f && ore_tone_speech_db(t)==0.f);
    assert(!ore_tone_start(NULL,0,0));
    assert(ore_tone_push(NULL,x,1)==ORE_TONE_INVALID);
    assert(ore_tone_push(t,NULL,0)==0);
    assert(ore_tone_push(t,NULL,1)==ORE_TONE_INVALID);
    assert(ore_tone_push(t,x,17)==ORE_TONE_FULL);
    assert(ore_tone_push(t,x,16)==ORE_TONE_OK);
    assert(ore_tone_frame_at(t,0,&f)==ORE_TONE_INVALID);
    assert(ore_tone_span_at(t,0,&sp)==ORE_TONE_INVALID);
    assert(ore_tone_finish(t,w,2,NULL,&a,b)==ORE_TONE_INVALID);
    w[1].start_ms=1; w[1].end_ms=2;
    assert(ore_tone_finish(t,w,2,NULL,&a,b)==ORE_TONE_INVALID);
    w[1].end_ms=1;
    assert(ore_tone_finish(t,w,2,NULL,&a,b)==0);
    assert(ore_tone_push(t,x,0)==ORE_TONE_FINISHED);
    assert(ore_tone_finish(t,NULL,0,NULL,&a,NULL)==ORE_TONE_FINISHED);
    assert(ore_tone_frame_at(t,1,&f)==ORE_TONE_INVALID);
    assert(ore_tone_frame_at(t,0,&f)==0);
    assert(ore_tone_spans(t)==0 && ore_tone_span_at(t,0,&sp)==ORE_TONE_INVALID);
    assert(ore_tone_start(t,ore_tone_bytes(16),0)==t);
    assert(ore_tone_finish(t,NULL,0,NULL,&a,NULL)==0 && !ore_tone_frames(t) && !ore_tone_spans(t));
    free(t);
}

static void test_outliers(void) {
    int i;
    ore_tone_result a;
    memset(x,0,sizeof x);
    a=analyze(0);
    assert(!a.marks && !a.pitch_hz.confidence);
    a=analyze(RATE);
    assert(!a.marks && !a.voice && !a.active_share.value);
    for (i=0;i<RATE;++i) x[i]=(i%2 ? NAN : INFINITY);
    a=analyze(RATE);
    assert(!a.marks && !a.voice && !a.pitch_hz.confidence);
    for (i=0;i<RATE;++i) x[i]=noise()*.3f;
    a=analyze(16);
    assert(!a.marks && !a.voice && a.pitch_hz.confidence<.2f);
    a=analyze(RATE);
    assert(!a.marks && a.voiced_share.value<.05f && !a.voice);
    for (i=0;i<RATE;++i) x[i]=(float)sin(2*PI*i*60/RATE)*.2f;
    a=analyze(RATE);
    assert(fabsf(a.pitch_hz.value-60)<1 && !a.marks && !a.voice);
    for (i=0;i<RATE;++i) x[i]=(float)sin(2*PI*i*125/RATE)*3;
    a=analyze(RATE);
    assert(!a.marks && a.pitch_hz.confidence<.2f && !a.effort_db.confidence);
}

static void test_formulas(void) {
    int i,k;
    int targets[]={65,90,120,190,260,300,375,410,460};
    ore_tone_result a;
    double phase=0;
    for (k=0;k<9;++k) {
        for (i=0;i<RATE;++i)
            x[i]=(i*targets[k])%RATE<RATE/10 ? .4f : 0;
        a=analyze(RATE);
        assert(fabsf(a.pitch_hz.value/targets[k]-1)<.01f);
        assert(a.voiced_share.value>.92f && a.range_st.value<.4f);
    }
    for (k=-1;k<=1;k+=2) {
        for (i=0;i<RATE;++i) {
            double hz=160+k*(120.0*i/RATE-60);
            phase+=2*PI*hz/RATE;
            x[i]=(float)sin(phase)*.3f;
        }
        a=analyze(RATE);
        assert(fabsf(a.pitch_hz.value-160)<2 && a.end_st.value*k>1);
        assert(fabsf(a.range_st.value-12*log2f(208.f/112))<.5f);
        assert(a.voiced_share.value>.96f);
    }
    for (i=0;i<RATE;++i) {
        phase+=2*PI*170*exp2(1.3*sin(2*PI*6*i/RATE)/12)/RATE;
        x[i]=(float)sin(phase)*.2f;
    }
    a=analyze(RATE);
    assert(a.trembling.value>.85f && a.trembling.confidence>.8f);
}

static void made_signal(void) {
    int i;
    double phase=0;
    for (i=0;i<4*RATE;++i) {
        double seconds=i/(double)RATE;
        double env=.13+.11*cos(2*PI*3.1*seconds);
        phase+=2*PI*(146+12*sin(2*PI*1.9*seconds))/RATE;
        x[i]=(float)(env*(sin(phase)+.6*sin(4*phase)+.25*sin(11*phase)+.06*noise()));
    }
}

/* Compare every output byte, not just rounded pitch or a checksum. */
static void test_stream(void) {
    int i, n=RATE*4-7, j;
    ore_tone *a=begin(n), *b=begin(n);
    ore_tone_word w[]={{0,480,3},{488,1000,4},{3000,3500,2},{3500,3999,3}};
    ore_tone_usual u={140,-7,11,8,0};
    ore_tone_result ra[5],rb[5];
    made_signal();
    memset(x+RATE,0,2*RATE*sizeof(float));
    x[71]=NAN;
    for (j=0;j<2;++j) {
        assert(ore_tone_start(a,ore_tone_bytes(n),n));
        assert(ore_tone_start(b,ore_tone_bytes(n),n));
        assert(!ore_tone_push(a,x,n));
        for (i=0;i<n;) {
            int m=j ? 1+(i*17)%861 : BLOCK;
            if (i+m>n) m=n-i;
            assert(!ore_tone_push(b,x+i,m));
            i+=m;
        }
        assert(!ore_tone_finish(a,w,4,&u,ra,ra+1));
        assert(!ore_tone_finish(b,w,4,&u,rb,rb+1));
        ore_tone_marks(w,4,&u,ra,ra+1);
        ore_tone_marks(w,4,&u,rb,rb+1);
        assert(!memcmp(ra,rb,sizeof ra));
        assert(ra[3].pause_ms.value==2000 && (ra[3].marks&ORE_TONE_LONG_PAUSE));
        assert(ra[0].pause_ms.value==2000 && ra[0].speed_lps.value>5);
        assert(ra[2].relative_db.confidence>0 && ra[1].length_ratio.value>0);
        for (i=0;i<(int)ore_tone_frames(a);++i) {
            ore_tone_frame f,g;
            assert(!ore_tone_frame_at(a,i,&f) && !ore_tone_frame_at(b,i,&g));
            assert(!memcmp(&f,&g,sizeof f));
        }
    }
    free(a); free(b);
}

static void long_take(int bench) {
    enum { SEC=600, WORDS=4*SEC, SAMPLES=SEC*RATE };
    ore_tone *a=begin(SAMPLES);
    ore_tone_word *words=malloc(WORDS*sizeof(*words));
    ore_tone_result take,*out=malloc(WORDS*sizeof(*out));
    ore_tone_usual u={145,-10,13,12,0};
    int i;
    clock_t start;
    assert(words && out);
    made_signal();
    for (i=0;i<WORDS;++i) {
        words[i].start_ms=i*250;
        words[i].end_ms=i*250+238;
        words[i].letters=i%5+1;
    }
    start=clock();
    assert(ore_tone_start(a,ore_tone_bytes(SAMPLES),SAMPLES));
    for (i=0;i<SAMPLES;i+=BLOCK) assert(!ore_tone_push(a,x+i%(RATE*4),BLOCK));
    assert(!ore_tone_finish(a,words,WORDS,&u,&take,out));
    ore_tone_marks(words,WORDS,&u,&take,out);
    if (bench) printf("600 s, 2400 words, 80 ms blocks, %zu bytes workspace, %.3f ms CPU/s\n",
                      ore_tone_bytes(SAMPLES),1000.*(clock()-start)/CLOCKS_PER_SEC/SEC);
    assert(ore_tone_frames(a)==60000 && fabsf(take.pitch_hz.value-146)<4);
    assert(!take.marks && !out[WORDS-1].marks);
    free(a); free(words); free(out);
}

/* Multi-band varying noise mimics unvoiced formant motion (whisper proxy).
   Verify: requires words to mark, survives <200 Hz hum, respects usual.level_db,
   detects a whispered stretch inside a spoken take with edges in pauses, and
   matches byte-for-byte across streaming chunks. */
static void fill_whisper(float *dst, int n, float amp) {
    /* 4 resonant formant bands on white noise with independently switching gains. */
    static const float cf[4] = {650.f, 1550.f, 2750.f, 4600.f};
    static const float r = .80f;
    float y1[4] = {0}, y2[4] = {0}, a1[4], a2[4];
    int i, k;
    for (k = 0; k < 4; ++k) {
        a1[k] = -2.f * r * (float)cos(2 * PI * cf[k] / RATE);
        a2[k] = r * r;
    }
    for (i = 0; i < n; ++i) {
        double t = i / (double)RATE;
        double syl = .25 + .75 * (.5 + .5 * sin(2 * PI * 3.7 * t));
        float s = 0, w = noise();
        for (k = 0; k < 4; ++k) {
            float y = .35f * w - a1[k] * y1[k] - a2[k] * y2[k];
            double g = .5 + .5 * sin(2 * PI * (1.7 + .91 * k) * t + k * 1.4);
            g = g * g * g * g;
            y2[k] = y1[k]; y1[k] = y;
            s += (float)g * y;
        }
        dst[i] = (float)(amp * syl * s);
    }
}

static void test_whisper_stretches(void) {
    enum { N = RATE * 8 };
    float *buf = calloc(N, sizeof(float));
    ore_tone *a = begin(N), *b = begin(N);
    ore_tone_word w_whole[] = {{200, 900, 4}, {1000, 1700, 5}};
    ore_tone_word w_mixed[] = {
        {200, 1000, 5}, {1100, 1900, 5},
        {2700, 3500, 5}, {3600, 4600, 6},
        {5700, 6600, 5}, {6700, 7600, 5}
    };
    ore_tone_result take, per[6], take_b, per_b[6];
    ore_tone_span sp;
    ore_tone_usual u_far = {145, -10, 12, 12, -12.f};
    ore_tone_usual u_near = {145, -10, 12, 12, -45.f};
    int i;
    double phase = 0;
    assert(buf);

    /* 1. Whole-take synthetic whisper + strong 120 Hz hum (+10 dB). */
    fill_whisper(buf + RATE / 5, RATE * 2, .08f);
    for (i = 0; i < RATE * 3; ++i)
        buf[i] += .12f * (float)sin(2 * PI * 120 * i / RATE) + .0004f * noise();
    assert(ore_tone_start(a, ore_tone_bytes(RATE * 3), RATE * 3));
    assert(!ore_tone_push(a, buf, RATE * 3));
    assert(!ore_tone_finish(a, NULL, 0, NULL, &take, NULL));
    ore_tone_marks(NULL, 0, NULL, &take, NULL);
    /* No recognised words -> NO ORE_TONE_WHISPERED mark! */
    assert(take.voice == ORE_TONE_WHISPER && !(take.marks & ORE_TONE_WHISPERED));
    assert(ore_tone_spans(a) == 1 && !ore_tone_span_at(a, 0, &sp) && sp.word_count == 0);
    assert(ore_tone_speech_db(a) < -20.f);

    /* Same audio WITH recognised words -> marked! */
    assert(ore_tone_start(a, ore_tone_bytes(RATE * 3), RATE * 3));
    assert(!ore_tone_push(a, buf, RATE * 3));
    assert(!ore_tone_finish(a, w_whole, 2, NULL, &take, per));
    ore_tone_marks(w_whole, 2, NULL, &take, per);
    assert((take.marks & ORE_TONE_WHISPERED) && (per[0].marks & ORE_TONE_WHISPERED));
    assert(ore_tone_spans(a) == 1 && !ore_tone_span_at(a, 0, &sp) && sp.word_count == 2);

    /* Personal level gate: quieter by >= 8 dB passes, close to usual fails. */
    assert(ore_tone_start(a, ore_tone_bytes(RATE * 3), RATE * 3));
    assert(!ore_tone_push(a, buf, RATE * 3));
    assert(!ore_tone_finish(a, w_whole, 2, &u_far, &take, per));
    ore_tone_marks(w_whole, 2, &u_far, &take, per);
    assert(take.marks & ORE_TONE_WHISPERED);

    assert(ore_tone_start(a, ore_tone_bytes(RATE * 3), RATE * 3));
    assert(!ore_tone_push(a, buf, RATE * 3));
    assert(!ore_tone_finish(a, w_whole, 2, &u_near, &take, per));
    ore_tone_marks(w_whole, 2, &u_near, &take, per);
    assert(!(take.marks & ORE_TONE_WHISPERED) && ore_tone_spans(a) == 0);

    /* 2. Mixed take: Spoken [0..2.2s] + Pause [2.2..2.6s] + Whisper [2.6..5.0s] + Pause [5.0..5.4s] + Spoken [5.4..8.0s] */
    memset(buf, 0, N * sizeof(float));
    for (i = 0; i < N; ++i) {
        double t = i / (double)RATE;
        if (t < 2.2 || t >= 5.4) {
            double env = .14 + .10 * cos(2 * PI * 3.2 * t);
            phase += 2 * PI * (150 + 10 * sin(2 * PI * 1.7 * t)) / RATE;
            buf[i] = (float)(env * (sin(phase) + .6 * sin(4 * phase) + .25 * sin(10 * phase)));
        }
    }
    fill_whisper(buf + (int)(2.6 * RATE), (int)(2.4 * RATE), .03f);
    for (i = 0; i < N; ++i) buf[i] += .08f * (float)sin(2 * PI * 100 * i / RATE) + .0005f * noise();

    assert(ore_tone_start(a, ore_tone_bytes(N), N));
    assert(!ore_tone_push(a, buf, N));
    assert(!ore_tone_finish(a, w_mixed, 6, NULL, &take, per));
    ore_tone_marks(w_mixed, 6, NULL, &take, per);

    assert(ore_tone_start(b, ore_tone_bytes(N), N));
    for (i = 0; i < N; i += BLOCK) assert(!ore_tone_push(b, buf + i, i + BLOCK <= N ? BLOCK : N - i));
    assert(!ore_tone_finish(b, w_mixed, 6, NULL, &take_b, per_b));
    ore_tone_marks(w_mixed, 6, NULL, &take_b, per_b);
    assert(!memcmp(&take, &take_b, sizeof take) && !memcmp(per, per_b, sizeof per));

    assert(!(take.marks & ORE_TONE_WHISPERED));
    assert(ore_tone_spans(a) == 1 && !ore_tone_span_at(a, 0, &sp));
    assert(sp.start_ms >= 2100 && sp.start_ms <= 2700);
    assert(sp.end_ms >= 4900 && sp.end_ms <= 5500);
    assert(!(per[0].marks & ORE_TONE_WHISPERED) && !(per[1].marks & ORE_TONE_WHISPERED));
    assert((per[2].marks & ORE_TONE_WHISPERED) && (per[3].marks & ORE_TONE_WHISPERED));
    assert(!(per[4].marks & ORE_TONE_WHISPERED) && !(per[5].marks & ORE_TONE_WHISPERED));

    /* The words do not move the stretch: the app measures without them and looks
       afterwards which words lie inside. */
    assert(ore_tone_start(b, ore_tone_bytes(N), N));
    assert(!ore_tone_push(b, buf, N));
    assert(!ore_tone_finish(b, NULL, 0, NULL, &take_b, NULL));
    {
        ore_tone_span alone;
        assert(ore_tone_spans(b) == 1 && !ore_tone_span_at(b, 0, &alone));
        assert(alone.start_ms == sp.start_ms && alone.end_ms == sp.end_ms);
        assert(alone.whisper == sp.whisper && alone.confidence == sp.confidence);
        assert(take_b.voice != ORE_TONE_WHISPER);
    }

    /* The same take, clipped in its whispered part: nothing is claimed. */
    for (i = (int)(2.6 * RATE); i < (int)(5.0 * RATE); ++i) buf[i] = buf[i] * 200.f > 1.f ? 1.f : buf[i] * 200.f < -1.f ? -1.f : buf[i] * 200.f;
    assert(ore_tone_start(b, ore_tone_bytes(N), N));
    assert(!ore_tone_push(b, buf, N));
    assert(!ore_tone_finish(b, NULL, 0, NULL, &take_b, NULL));
    assert(ore_tone_spans(b) == 0);

    /* 3. Desk-room whisper (~10 dB over room with colored noise + <200 Hz hum, -50 dBFS 16-bit). */
    memset(buf, 0, RATE * 3 * sizeof(float));
    fill_whisper(buf + RATE / 5, RATE * 2, .0035f);
    {
        float lp = 0.f, pink = 0.f;
        for (i = 0; i < RATE * 3; ++i) {
            float w = noise();
            pink = .88f * pink + .12f * w;
            lp = .95f * lp + .05f * w;
            buf[i] += .0055f * lp + .0016f * pink + .0025f * (float)sin(2 * PI * 120 * i / RATE);
            /* 16-bit quantization */
            buf[i] = (float)((int)(buf[i] * 32768.f)) / 32768.f;
        }
    }
    assert(ore_tone_start(a, ore_tone_bytes(RATE * 3), RATE * 3));
    assert(!ore_tone_push(a, buf, RATE * 3));
    assert(!ore_tone_finish(a, w_whole, 2, NULL, &take, per));
    ore_tone_marks(w_whole, 2, NULL, &take, per);
    assert((take.marks & ORE_TONE_WHISPERED) && ore_tone_spans(a) == 1);

    /* 4. Spoken take with AGC-boosted flat room tail + brief unvoiced edge word -> NOT marked! */
    memset(buf, 0, N * sizeof(float));
    for (i = 0; i < (int)(5.5 * RATE); ++i) {
        double t = i / (double)RATE;
        double env = .14 + .10 * cos(2 * PI * 3.2 * t);
        phase += 2 * PI * (150 + 10 * sin(2 * PI * 1.7 * t)) / RATE;
        buf[i] = (float)(env * (sin(phase) + .6 * sin(4 * phase) + .25 * sin(10 * phase)));
    }
    /* Brief 450 ms unvoiced burst followed by 1.8 s flat AGC-boosted room noise (16 dB quieter). */
    fill_whisper(buf + (int)(5.7 * RATE), (int)(0.45 * RATE), .10f);
    for (i = (int)(5.7 * RATE); i < N; ++i) buf[i] += .0035f * noise();
    assert(ore_tone_start(a, ore_tone_bytes(N), N));
    assert(!ore_tone_push(a, buf, N));
    assert(!ore_tone_finish(a, w_mixed, 6, NULL, &take, per));
    ore_tone_marks(w_mixed, 6, NULL, &take, per);
    assert(!(take.marks & ORE_TONE_WHISPERED) && ore_tone_spans(a) == 0);

    free(buf); free(a); free(b);
}

int main(int argc, char **argv) {
    if (argc>1 && !strcmp(argv[1],"--bench")) { long_take(1); return 0; }
    test_errors();
    test_outliers();
    test_formulas();
    test_stream();
    test_whisper_stretches();
    long_take(0);
    puts("C formula, edge, stream, whisper-stretch and duration tests passed");
    return 0;
}
