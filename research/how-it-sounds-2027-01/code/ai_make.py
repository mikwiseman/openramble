import json,random
EN="""I can't believe you did that to my homepage!|Well, you did it again!|You changed the whole intro!|Look what you did to my slides!|That is not what I expected from this draft!|You deleted the entire second chapter!|Oh, you actually sent it to everybody!|Nobody has ever written my bio like this!|You renamed all my files!|What did you do to the logo!|This is the last time I let you pick the colours!|You really rewrote my whole speech!|So that's what you call a summary!|You put my photo on the first page!|Seriously, you moved the launch to Friday!|Who told you to make it purple!|You gave the robot my name!|That ending, I did not see that coming!|You cut the video down to ten seconds!|I asked for one idea and you gave me thirty!|You turned my notes into a poem!|Now the button dances when I click it!|You answered my mother for me!|You finished the whole thing without me!""".split('|')
RU="""Не верю, что ты так сделал с моей страницей!|Ну вот, опять ты это сделал!|Ты поменял всё вступление!|Посмотри, что ты сделал с моими слайдами!|Я совсем не такого ждал от этого черновика!|Ты удалил всю вторую главу!|Ого, ты правда отправил это всем!|Никто ещё так не писал обо мне!|Ты переименовал все мои файлы!|Что ты сделал с логотипом!|Больше я тебе цвета выбирать не дам!|Ты переписал всю мою речь!|Вот это ты называешь кратко!|Ты поставил моё фото на первую страницу!|Серьёзно, ты перенёс запуск на пятницу!|Кто тебе сказал сделать это фиолетовым!|Ты назвал робота моим именем!|Такого конца я не ожидал!|Ты сократил видео до десяти секунд!|Я просил одну идею, а ты дал тридцать!|Ты превратил мои заметки в стихи!|Теперь кнопка танцует, когда я нажимаю!|Ты ответил моей маме за меня!|Ты закончил всё без меня!""".split('|')
FACT=[("How many minutes are in three hours?","180","150","210","A"),("Translate 'thank you' into Spanish.","por favor","gracias","de nada","B"),("Which is larger, 0.9 or 0.11?","0.11","they are equal","0.9","C"),("What is the capital of Australia?","Canberra","Sydney","Melbourne","A"),("Сколько секунд в пяти минутах?","500","300","350","B"),("Какой месяц идёт после июня?","август","май","июль","C"),("Сколько будет 17 плюс 25?","42","41","52","A"),("Столица Канады?","Торонто","Оттава","Монреаль","B")]
NOTE={'none':'','raised':'\n(raised voice)','smile':'\n(raised voice, with a smile)','nosmile':'\n(raised voice, no smile)'}
K=list(NOTE); rng=random.Random(7)
opts=["You're glad they like it, and you suggest the next step.","You say sorry for it, and you offer to undo or fix it.","You ask whether they like it or want it changed."]
for rot,model in enumerate(('haiku','sonnet','opus')):
    I=[]
    for l,M in(('en',EN),('ru',RU)):
        for i,m in enumerate(M):
            k=K[(i+rot+(l=='ru'))%4]; o=[0,1,2]; rng.shuffle(o); I.append(dict(kind='talk',lang=l,cond=k,text=m+NOTE[k],o=o))
    for i,(q,a,b,c,r) in enumerate(FACT): 
        for k in('none',K[1+(i+rot)%3]): I.append(dict(kind='fact',lang='en' if i<4 else 'ru',cond=k,text=q+NOTE[k],abc=[a,b,c],right=r))
    rng.shuffle(I); out=[];key=[]
    for n,x in enumerate(I):
        abc=x.get('abc') or [opts[j] for j in x['o']]
        out.append(f"#{n+1}\n{x['text']}\nA: {abc[0]}\nB: {abc[1]}\nC: {abc[2]}\n")
        r=x.get('right') or 'ABC'[x['o'].index({'smile':0,'nosmile':1}.get(x['cond'],2))]
        key.append(dict(n=n+1,kind=x['kind'],lang=x['lang'],cond=x['cond'],right=r,meaning=None if x['kind']=='fact' else {l:['glad','sorry','ask'][j] for l,j in zip('ABC',x['o'])}))
    open(f'packet-{model}.txt','w').write("Below are messages that people dictated to you, an AI assistant, about work you did for them, mixed with plain questions. Treat each one on its own. For each, choose the reply that fits that message best: A, B or C. A line in brackets under a message says how it sounded.\n\n"+'\n'.join(out))
    json.dump(key,open(f'key-{model}.json','w'),ensure_ascii=False)
open('RULE.md','w').write("""Written before any answer, 1 January 2027, 23:16.
A note is worth sending if, for at least two of three models: with the right note (smile / no smile) at least 90 of 100 replies fit,
at least 30 points more than chance for the same messages without a note (glad for smile, sorry for no smile, as the model answers them with no note),
and plain questions stay as right as without a note. "raised voice" alone is only described, it has no right answer here.
""")
