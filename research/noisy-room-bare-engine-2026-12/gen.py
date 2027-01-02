"""Генератор набора: цель (say) + фоновая речь другого голоса при SNR +10/0/-5 дБ.
Что делает: пишет audio/<id>_<cond>.wav (16 кГц моно) и manifest.json с эталонными текстами.
Чего не делает: не заменяет живую комнату; TTS-голоса синтетические, это ограничение замера."""
import subprocess, json, wave, numpy as np, os
EN=["Please send the invoice to the finance team by Friday afternoon.","The meeting moved to three thirty so we can review the budget together.","Remind me to buy milk bread and two dozen eggs on the way home.","Our new release fixes the crash that happened when the file was empty.","Turn the heating down a little and close the window in the kitchen.","Tell Anna that the train arrives at nine fifteen on platform four.","I would like to book a table for six people tomorrow evening.","The quarterly report shows revenue grew by twelve percent this year.","Write a short note thanking the team for the great work last week.","Can you check whether the package was delivered to the front door."]
RU=["Пожалуйста отправь счёт в бухгалтерию до пятницы.","Встреча перенесена на три тридцать, там посмотрим бюджет.","Напомни мне купить молоко хлеб и десяток яиц по дороге домой.","В новой версии исправлена ошибка при открытии пустого файла.","Сделай отопление потише и закрой окно на кухне.","Скажи Ане что поезд приходит в девять пятнадцать на четвёртый путь."]
BG_EN=["Yesterday we talked about the garden and how the tomatoes are growing so slowly this summer, and my sister said she wants to repaint the fence before autumn arrives.","So then the waiter came back and told us the kitchen was closed, which was strange because the sign on the door said they were open until midnight every single day."]
BG_RU=["Вчера мы долго говорили про дачу и про то что помидоры в этом году растут очень медленно, а сестра хочет покрасить забор до осени.","И тогда официант вернулся и сказал что кухня уже закрыта, хотя на двери написано что они работают до полуночи каждый день."]
def tts(text,voice,path):
    """Синтез фразы голосом macOS (say) в WAV 16 кГц моно через afconvert; голос должен быть установлен в системе."""
    a=path+'.aiff'; subprocess.run(['say','-v',voice,'-o',a,text],check=True)
    subprocess.run(['afconvert','-f','WAVE','-d','LEI16@16000','-c','1',a,path],check=True); os.remove(a)


def rd(p):
    """Читает 16-битный WAV в float32 от -1 до 1."""
    w=wave.open(p); return np.frombuffer(w.readframes(w.getnframes()),dtype=np.int16).astype(np.float32)/32768


def wr(p,x):
    """Пишет float-сигнал в 16-битный WAV 16 кГц моно, обрезая выход за -1..1."""
    x=np.clip(x,-1,1); w=wave.open(p,'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes((x*32767).astype(np.int16).tobytes()); w.close()


def rms(x):
    """Среднеквадратичная громкость сигнала. Считается по клипу вместе с паузами 0,5 с, отсюда сдвиг подписей SNR на ~1,1 дБ (оговорка в статье)."""
    return float(np.sqrt(np.mean(x**2))+1e-9)


def mk(lang,i,text,voice,bgs,man):
    """Пишет клипы одной фразы: clean, snr10/0/-5 (SNR цели к фону) и bgonly (цель молчит); добавляет строки в man."""
    p=f'audio/tmp/t_{lang}{i}.wav'; tts(text,voice,p); x=rd(p); pad=np.zeros(8000,np.float32); x=np.concatenate([pad,x,pad])
    bg=bgs[lang][i%2]; bg=np.tile(bg,int(np.ceil(len(x)/len(bg))+1))[:len(x)]
    rid=f'{lang}{i:02d}'; wr(f'audio/{rid}_clean.wav',x); man.append(dict(id=rid,cond='clean',lang=lang,ref=text))
    for snr in (10,0,-5):
        m=x+bg*(rms(x)/rms(bg))/(10**(snr/20)); wr(f'audio/{rid}_snr{snr}.wav',m/max(1,np.abs(m).max()))
        man.append(dict(id=rid,cond=f'snr{snr}',lang=lang,ref=text))
    # цель молчит, говорят только другие
    wr(f'audio/{rid}_bgonly.wav',bg*0.1/rms(bg)); man.append(dict(id=rid,cond='bgonly',lang=lang,ref=''))


def main():
    """Строит весь набор (85 клипов) в audio/ и manifest.json. Перезаписывает их, поэтому запускается только явно."""
    os.makedirs('audio/tmp',exist_ok=True)
    man=[]
    bgs={'en':[],'ru':[]}
    for i,t in enumerate(BG_EN):
        p=f'audio/tmp/bg_en{i}.wav'; tts(t,'Daniel' if i==0 else 'Karen',p); bgs['en'].append(rd(p))
    for i,t in enumerate(BG_RU):
        p=f'audio/tmp/bg_ru{i}.wav'; tts(t,'Yuri',p); bgs['ru'].append(rd(p))  # другой голос, не Milena
    for i,t in enumerate(EN): mk('en',i,t,'Samantha',bgs,man)
    for i,t in enumerate(RU): mk('ru',i,t,'Milena',bgs,man)
    # шумы без речи: белый и розоватый
    rng=np.random.default_rng(1)
    for k in range(5):
        n=rng.normal(0,1,16000*5).astype(np.float32); n=np.convolve(n,np.ones(1+k*4)/(1+k*4),'same'); wr(f'audio/noise{k}_noise.wav',n*0.1/rms(n)); man.append(dict(id=f'noise{k}',cond='noise',lang='en',ref=''))
    json.dump(man,open('manifest.json','w',encoding='utf-8'),ensure_ascii=False,indent=1); print(len(man),'clips')


if __name__=='__main__':
    main()
