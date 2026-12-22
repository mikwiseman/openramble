package com.waiwai.openramble.model

import java.util.Locale

/**
 * Whether a heard word is one people say all the time. A rule that always rewrites such a word would spoil
 * the next sentence that means it, so "Always write it this way" starts off for it.
 *
 * Android has no spelling list an app can ask on every phone, so the answer is a plain one: every word of up
 * to four letters, and the common longer ones of the languages spoken to Ramble most. The desktop app reads
 * the list from this file (`apps/desktop/src-tauri/src/ordinary.rs`).
 */
object OrdinaryWords {
    private const val SHORT = 4

    fun contains(word: String): Boolean {
        val plain = word.trim().lowercase(Locale.ROOT).replace('’', '\'')
        return plain.length <= SHORT || plain in longer
    }

    private val longer: Set<String> by lazy { LONGER.split(Regex("""\s+""")).filter { it.isNotEmpty() }.toSet() }

    private const val LONGER = """
        about above accept across action actually address after afternoon again against agree allow almost alone
        along already although always among amount another answer anyone anything apart apple apply april around
        asked august autumn because become before began behind being believe below better between beyond board bread
        break breakfast bring brother brought brown build button buying called can't cannot carry catch cause center
        chair chance change changed changes check children choose class clean clear click close cloud coach coffee
        color coming company complete contact correct could couldn't count country course court cover create daily
        daughter decide deliver delivery design detail didn't different doctor doesn't doing dollar don't double
        dream dress drink drive during early eight either email empty enjoy enough enter evening event every
        everybody everyone everything exactly example expect expensive explain extra family father fewer fifteen
        fifty figure final finger finish finished first floor follow force forget forty forward found fresh friday
        friend friends front further garden getting given giving glass going gonna google great green ground group
        growing hadn't happen happened happy hasn't haven't having heard heavy hello here's herself himself history
        holiday hospital hotel house however hundred hurry husband important inside instead isn't issue itself
        january joint judge juice kitchen known laptop large later laugh leader learn learned least leave leaving
        lesson let's letter level light likely limit listen little living local longer looking lunch machine makes
        making manager market match matter maybe meant meeting member mention message middle might million minute
        minutes mobile model moment monday money month months morning mother movie music myself named nearly needed
        needs never night north nothing november number october offer office often online opened orange order other
        others ought outside paper parent parents party pause peace pencil people perhaps person phone picture piece
        place plain plane planet plans plant plate played player please pocket point possible power present press
        pretty price print private probably problem product program project proper public purple quarter question
        quick quickly quiet quite quote radio raise range rather reach reading ready realize really reason receive
        record remember remove repeat reply report request require reserve result return right river round route
        running saturday saying schedule school screen search second section seems selection sending sense sentence
        september series serve service seven several shall share shared she's sheet short should shouldn't shown
        simple simply since single sister sixty sleep slowly small smart smile social someone something sometimes
        sorry sound south space speak special spend spring square staff stage stand start started state station
        staying steal steel still stone stopped store story straight street strong student study stuff style subject
        success sugar suggest summer sunday support surprise sweet system table taken taking talked talking teacher
        telephone tests thank thanks that's their theirs themselves there there's therefore these they'd they'll
        they're they've thing things think thinking third those though thought thousand three through throughout
        thursday ticket times tired title today together tomorrow tonight topic total touch toward towards track
        traffic train travel tried truck trust truth trying tuesday twelve twenty twice typing under understand
        until update using usual usually value version video village visit voice waiting walking wanna wanted wasn't
        waste watch water we'll we're we've weather wednesday weekend weeks weight weird welcome weren't what's
        where where's whether which while white who's whole whose window winter wished without woman women won't
        words worked worker working world worry worse worst worth would wouldn't write writing written wrong yellow
        yesterday you'd you'll you're you've young yours yourself

        больше будем будет будете будто будут бывает важно вашего вашей вечер вечером видел видеть видишь вместе
        вместо возможно вообще вопрос вопросы восемь времени время всегда всего всякий второй говорил говорила
        говорит говорить говорю город давай давайте делаем делает делать делаю деньги десять дорога другая другие
        другого другой думает думать думаю единственный ездить завтра затем зачем здесь знаем знает знаете знаешь
        знать значит именно иногда каждая каждые каждый кажется какая какие какого какой какую когда конец конечно
        которая которого которое которой которую которые который которых кроме круто куда-то лучше люблю любой людей
        маленький между меньше месяц минут минута минуту моего моему может можете можешь можно момент наконец
        написал написать например начала начало нашего нашей наших недавно неделю неделя нельзя нибудь никак никогда
        никто ничего новая новое новые новый нормально нужен нужна нужно нужны общем однако опять отлично очень
        первая первый перед плохо подожди пойдем пойду пойдём помнишь помню понимаешь понимаю понял понятно понять
        поскольку после последний посмотреть потом потому почему почти поэтому правда правильно привет примерно
        просто против прямо работа работает работать работу разве раньше решил сегодня сейчас семья скажем скажи
        сказал сказала сказали сказать сколько скоро слишком слова слово слышу сначала снова совсем спасибо сразу
        стало стоит страна такая также такие такого такое такой такую теперь тогда только точно третий туда-сюда
        тысяч тысяча убедиться увидел уровень утром хорошая хороший хорошо хотел хотела хотеть хотим хотите хочет
        хочется хочешь часов часто через четыре число что-то чтобы чтото шесть этими этого этому

        бачив бачила бачити будемо будуть більше важливо вечір взагалі вчитися вчора гарно говорив говорити добре
        додому думати дякую завжди зараз звичайно знаємо знаєте знаєш зробити казати кожен кожна коли-небудь краще
        людина мабуть менше можемо можеш можна навіть навіщо написати наприклад ніколи нічого однак п'ять перший
        питання потрібно потім привіт після раніше робити робота розумію сказав сказати скільки сьогодні такий також
        тепер тільки хвилин хвилину хотів хочеш чотири іноді

        allem allen aller alles andere anderen anders anfang arbeit arbeiten besser bevor bisschen bitte brauche
        brauchen braucht bringen damit danach danke daran darauf daraus darum darüber davon deine deinen denen denke
        denken deren diese diesem diesen dieser dieses durch einem einen einer eines einfach einige einmal endlich
        etwas fertig finde finden frage fragen freund früher ganze geben gegen gehen gemacht genau genug gerade
        gesagt gestern gewesen glaube gleich große guten haben hallo hatte hatten heißt heute hinter ihnen ihrem
        ihren ihrer immer jeden jeder jedes jemand jetzt keine keinen kommen kommt konnte kurze können könnte lange
        lassen leben letzte leute liegt machen macht manchmal meine meinem meinen meiner menschen minuten mittag
        morgen musste möchte mögen möglich müssen natürlich neben nehmen nicht nichts nochmal nummer nächste richtig
        sachen sagen sagte schon schreiben schön sehen seine seinem seinen seiner selbst sicher sieht sollen sollte
        sondern sonst sprechen später stadt stehen steht stimmt stunde stunden trotzdem unser unsere unter viele
        vielen vielleicht wahrscheinlich warum weiter welche welcher wenig weniger werde werden wichtig wieder wieso
        wieviel willst wirklich wissen woche wochen wohin wollen wollte worden wurde wurden würde würden zeigen
        zuerst zurück zusammen zwanzig zwischen überhaupt

        ainsi alors après argent assez attends aucun aujourd'hui aurait aussi autre autres avaient avait avant avoir
        avons beaucoup besoin bientôt bonjour bonne c'est c'était celle celui certain cette chacun chaque chose
        choses comme comment compris contre d'abord d'accord d'autres demain depuis dernier dernière derrière devant
        devrait difficile donner elles encore enfin ensemble ensuite entre envie est-ce exactement exemple faire
        faisait faites faudrait façon finalement grande heure heures j'avais jamais jours jusque juste laisse leurs
        lorsque maintenant maison merci mettre mieux moins monde mêmes n'est nombre notre nouveau nouvelle parce
        parfois parler partir pendant pense penser personne petit petite peut-être peuvent plusieurs plutôt pourquoi
        pourrait pouvoir premier première prendre presque prochain puisque qu'elle qu'est qu'il quand quatre quelle
        quelque quelques raison regarde s'est savoir semaine serait seulement simplement sommes souvent surtout
        tellement temps toujours toute toutes travail trouve trouver venir vient vingt voilà votre voulais vouloir
        voyez vraiment étaient était

        ahora alguien alguna algunas alguno algunos amigo antes aparte aquel aquella aquello bastante buena buenas
        bueno buenos cierto claro contra cualquier cuando cuanto cuatro cuándo cuánto debajo decir dentro desde
        después detrás dicho dinero donde durante dónde ellas ellos embargo empezar encima entonces estaba estaban
        estado estamos estar estas estos estoy estuvo están exactamente fuera fueron gente gracias gusta hablar
        había hacer haces hacia hasta hecho hemos hombre horas hubiera igual importante incluso jamás juntos justo
        largo luego lugar lunes manera mayor mañana mejor menos mientras minutos misma mismo momento mucha muchas
        mucho muchos mujer mundo nadie necesito noche nosotros nuestra nuestro nueva nuevo nunca otras otros palabra
        parece parte pasado pensar pequeño personas podemos poder podría porque posible primera primero problema
        pronto puede pueden puedes puedo quería quien quiere quieres quiero quizás quién realmente saber sabes
        segundo seguro según semana sería siempre siendo siguiente sobre solamente somos también tampoco tanto tarde
        tenemos tener tengo tenía tiempo tiene tienen tienes todas todavía todos trabajo usted ustedes vamos varias
        veces verdad viene

        abbiamo adesso alcuni allora altra altre altri altro anche ancora andare appena avere avete aveva bisogno
        buona buongiorno buono capito certo chiaro cinque comunque contro credo della delle dello detto dovrebbe
        erano esempio essere fatto forse fuori giorni giorno giusto grazie hanno insieme invece lavoro lontano lungo
        magari mattina meglio mentre mezzo migliore minuti molta molte molti molto mondo nella nelle nessun nessuno
        niente nostra nostro nulla numero nuova nuovo ognuno oltre oppure perché perciò persona persone piace
        piccolo possiamo posso possono potrebbe presto prima primo proprio qualche qualcosa qualcuno quale quando
        quanto quasi quattro quella quelli quello questa queste questi questo quindi sapere scrivere secondo sempre
        senza serve settimana siamo sicuro solito sopra soprattutto sotto stare stata stato stessa stesso subito
        tardi tempo troppo trovare tutta tutte tutti tutto ultima ultimo vedere vediamo verso vicino voglio volta
        volte vostra vostro vuole

        agora ainda algum alguma algumas alguns alguém aliás amanhã apenas aquela aquele aquilo assim através
        brigado coisa coisas deles demais depois dessa desse desta deste devagar dinheiro disse dizer então estava
        estou estão exemplo falar fazendo fazer feito ficar ficou foram fosse gosto havia homem junto maior maioria
        manhã melhor mesma mesmo minha minhas muita muitas muito muitos mulher naquele nenhum nessa nesse nesta
        neste ninguém noite nossa nosso obrigada obrigado ontem outra outras outro outros palavra pequeno perto
        pessoa pessoas podem podia porquê possível pouca pouco precisa preciso primeira primeiro próprio próximo
        qualquer quarto quase quatro quero sendo senhor seria somente sozinho também tenho tentar teria tinha
        trabalho verdade vezes vocês

        bardziej bardzo byłem będzie będziemy chcemy chcesz chciałbym chciałem chodzi chyba ciągle czasem czasu
        czego czekaj czemu cztery często człowiek dlaczego dlatego dobra dobry dobrze dokładnie dopiero drugi dzieci
        dzień dzisiaj dzięki dziękuję gdyby gdzie godzin godzina inaczej innych jakby jakie jakiś jednak jestem
        jesteś jesteśmy jeszcze jeśli jeżeli jutro każda każdy kiedy kilka koniec która które którego której który
        których którzy lepiej ludzi ludzie miejsce miesiąc minut między możemy możesz można musimy musisz muszę
        myślisz myślę nadal naprawdę następny nawet niestety nigdy oczywiście ostatni ponieważ potem potrzebuję
        powiedział powiedzieć praca pracy prawda prawie prawo prostu proszę przecież przed przede przez przykład
        pytanie razem robić rozumiem różne spokojnie sposób spotkanie swoje szybko słowo takie także teraz trochę
        trzeba tutaj tydzień tylko tysiąc udało wczoraj wiedzieć wiele wiesz więcej wszyscy wszystkie wszystko
        właśnie zaraz zawsze znowu został zrobić żadne życie

        achter alleen altijd beetje begin beter bijna binnen boven daarna daarom dingen eerst eerste eigenlijk
        elkaar enkele ergens gedaan gewoon gisteren goede graag groot grote hebben heeft helemaal hetzelfde hierna
        hoeveel ieder iedereen iemand jullie kleine komen kunnen laatste laten leven lijkt links maken mensen meteen
        misschien moest moeten mogelijk natuurlijk nemen niemand niets nieuwe nodig nooit omdat onder ongeveer
        precies probleem samen schrijven sinds staan steeds straks tegen terug tussen vanaf vandaag verder volgende
        vooral vraag vragen waarom wachten wanneer waren weinig werken weten wilde willen wordt zeggen zeker zitten
        zoals zonder zouden

        άλλες άλλοι άλλος άνθρωποι άνθρωπος έπρεπε έχεις έχετε έχουμε έχουν ήθελα ακριβώς ακόμα ακόμη αλλιώς ανάμεσα
        αργότερα αρκετά αυτές αυτήν αυτοί αυτού αυτός αύριο βέβαια βράδυ γίνει γίνεται γιατί γράψω δηλαδή δουλειά
        δύσκολο είμαι είμαστε είναι είσαι είχαν εκείνο ελπίζω εμείς εντάξει επίσης επειδή εσείς ευχαριστώ εύκολα
        θέλει θέλεις θέλουμε κάνει κάνεις κάνουμε κάποια κάποιος κάπου καλημέρα καλύτερα κόσμος λεπτά λοιπόν μάλλον
        μέχρι μήνας μικρό μιλάω μπορεί μπορείς μπορούμε μπορώ μόλις νομίζω ξέρεις πάντα παρακαλώ πολλά πολλές πράγμα
        πράγματα πρέπει πρόβλημα πρώτα πρώτη πρώτο πρώτος σήμερα σίγουρα συγγνώμη συνήθως σχεδόν σωστά τέσσερα
        τίποτα τελικά υπάρχει υπάρχουν φορές χρειάζεται χρόνια χρόνος χωρίς

        אומרים אומרת אותנו אחרים אנחנו אנשים אפילו בבוקר בבקשה בדיוק בינתיים במקום בשבוע בשביל דברים הביתה הולכים
        הולכת היינו הייתה הייתי השבוע חושבת יודעים יודעת יכולה יכולים כאילו כמובן כנראה כשאני להגיד להיות לכתוב
        לעשות לפעמים לראות מילים מישהו מספיק מצוין עבודה עדיין עושים עכשיו פגישה צריכה צריכים ראשון רוצים שלושה
    """
}
