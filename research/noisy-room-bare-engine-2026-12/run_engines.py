"""Прогон движка по manifest.json -> out/<engine>.json {clip: {text, sec}}. Ничего не оценивает.

Запуск: python run_engines.py ore | whisper-<size> (например whisper-small).
Пути к ore-cli и модели берутся из ORE_BIN и ORE_MODEL; без них: ore-cli из $PATH и модель рядом.
Сбой ore-cli падает громко (check=True), а не пишется пустым текстом как «0 слов».
"""
import json,os,shutil,subprocess,sys,time
from pathlib import Path

ORE=os.environ.get('ORE_BIN','ore-cli')
GG=os.environ.get('ORE_MODEL','openramble-voice-v3-Q4_K_M.gguf')


def main(eng):
    """Гоняет один движок и пишет out/<engine>.json после всех ответов."""
    if eng!='ore' and not (eng.startswith('whisper-') and len(eng)>len('whisper-')):
        sys.exit(f'неизвестный движок {eng!r}: нужен ore или whisper-<size>')
    Path('out').mkdir(exist_ok=True)
    # Старые ответы удаляем заранее: после сбоя score.py упадёт, а не посчитает прошлый прогон.
    (Path('out')/f'{eng}.json').unlink(missing_ok=True)
    if eng=='ore':
        # ORE_BIN может быть путём или именем из $PATH; модель обязана быть файлом
        global ORE
        # один раз превращаем ORE_BIN в абсолютный путь: файл рядом или имя из $PATH; запускаем ровно его
        ore=ORE if os.path.isfile(ORE) else shutil.which(ORE)
        if not ore: sys.exit(f'нет ore-cli {ORE}: задайте ORE_BIN')
        ORE=os.path.abspath(ore)  # и для файла рядом, и для относительного каталога в $PATH
        if not os.path.exists(GG): sys.exit(f'нет файла {GG}: задайте ORE_MODEL')
    else:
        from faster_whisper import WhisperModel
        m=WhisperModel(eng.split('-',1)[1],device='cpu',compute_type='int8')
    man=json.loads(Path('manifest.json').read_text(encoding='utf-8')); out={}
    for c in man:
        f=f"audio/{c['id']}_{c['cond']}.wav"; t=time.time()
        if eng=='ore':
            r=subprocess.run([ORE,'run',GG,f],capture_output=True,text=True,check=True); txt=r.stdout.strip()
        else:
            segs,_=m.transcribe(f,beam_size=5,language=None,vad_filter=False); txt=' '.join(s.text.strip() for s in segs)
        out[f"{c['id']}_{c['cond']}"]=dict(text=txt,sec=round(time.time()-t,2))
    (Path('out')/f'{eng}.json').write_text(json.dumps(out,ensure_ascii=False,indent=1),encoding='utf-8')
    print(eng,'done',len(out))


if __name__=='__main__':
    main(sys.argv[1] if len(sys.argv)>1 else '')
