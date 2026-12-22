import Foundation

/// The words a question is built with and that say nothing about what is
/// looked for: "what did we decide about the lease" is a search for "decide"
/// and "lease".
///
/// A list leaves out a word that is a thing in another language the same
/// person may speak: German "war" and "die", French "son". Written without
/// capitals and accents, the way search compares words.
enum RecallStopWords {
    /// Which of these words to ignore. The language whose list explains most
    /// of them decides; when several do equally well, only what they agree on
    /// is ignored.
    static func ignored(in words: [String]) -> Set<String> {
        let typed = Set(words)
        var most = 1
        var ignored: Set<String> = []
        for list in lists.values {
            let known = typed.intersection(list)
            if known.count > most {
                most = known.count
                ignored = known
            } else if known.count == most {
                ignored = ignored.isEmpty ? known : ignored.intersection(known)
            }
        }
        return ignored
    }

    static let lists: [String: Set<String>] = [
        "en": """
            a an the and or but if of to in on at by for from with about into over as is am are was were be been do \
            does did has have had i me my we us our you your he him his she her it its they them their this that these \
            those there what when where which who whom why how whats said say says tell told can could would should
            """,
        "ru": """
            а и или но да же ли бы не ни в во на о об обо от до за из изо к ко с со у по под над при про для без через \
            между я мне меня мной мой моя мое мои мы нас нам нами наш наша наше наши ты тебя тебе вы вас вам ваш он его \
            ему она ее ей оно они их им это этот эта эти тот та то те что чем чего кто кого кому как когда где куда \
            откуда какой какая какое какие почему зачем сколько был была было были есть будет сказал сказала сказали \
            говорил говорила говорили
            """,
        "bg": """
            а и или но да не ли в във на о от до за из към с със у по под над при про без през между аз ме ми мен моя \
            мой ние нас ни нашия ти те теб вие вас ви той него му тя нея и то те тях им това този тази тези онзи какво \
            какъв каква какви кой кого кога къде как защо колко беше бяха е са съм сме ще каза казах казахме
            """,
        "uk": """
            а і й та або але же чи б би не ні в у на о об від до за із з зі к ко по під над при про для без через між я \
            мене мені мій моя моє мої ми нас нам наш наша наше наші ти тебе тобі ви вас вам ваш він його йому вона її \
            їй воно вони їх їм це цей ця ці той та те ті що чим чого хто кого кому як коли де куди звідки який яка яке \
            які чому навіщо скільки був була було були є буде сказав сказала сказали казав казала казали
            """,
        "hr": """
            a i ili ali da ne ni li u na o od do za iz k ka s sa po pod nad pri bez kroz izmedu ja me mi meni moj moja \
            moje mi nas nam nas nasa nase ti te tebe vi vas vam on ga mu ona je njoj ono oni ih im to taj ta ti ovo \
            ovaj ova sto sta tko koga kad kada gdje kako koji koja koje zasto koliko bio bila bilo bili je su sam smo \
            ce rekao rekla rekli
            """,
        "cs": """
            a i nebo ale ze ne ni li v ve na o od do za z ze k ke s se u po pod nad pri pro bez pres mezi ja me mi mne \
            muj moje my nas nam nase ty te ti vy vas vam on ho jeho mu ona ji ono oni je jich jim to ten ta ty tento \
            tato co kdo koho kdy kde jak jaky jaka jake ktery ktera ktere proc kolik byl byla bylo byli je jsou jsem \
            jsme bude rekl rekla rekli
            """,
        "sk": """
            a i alebo ale ze nie ani ci v vo na o od do za z zo k ku s so u po pod nad pri pre bez cez medzi ja ma mi \
            mna moj moja moje my nas nam nase ty ta ti vy vas vam on ho jeho mu ona ju jej ono oni ich im to ten tento \
            tato co kto koho kedy kde ako aky aka ake ktory ktora ktore preco kolko bol bola bolo boli je su som sme \
            bude povedal povedala povedali
            """,
        "sl": """
            a in ali pa da ne ni v na o od do za iz k h s z pri po pod nad brez med jaz me mi mene moj moja moje mi nas \
            nam nas nase ti te tebe vi vas vam on ga mu ona jo njej ono oni jih jim to ta ti tisti kaj kdo koga kdaj \
            kje kako kateri katera katero zakaj koliko bil bila bilo bili je so sem smo bo rekel rekla rekli
            """,
        "pl": """
            a i lub albo ale ze nie ni czy w we na o od do za z ze k ku u po pod nad przy dla bez przez miedzy ja mnie \
            mi moj moja moje my nas nam nasz nasza nasze ty ciebie ci wy was wam on go jego mu ona jej ono oni ich im \
            to ten ta te tego co kto kogo kiedy gdzie jak jaki jaka jakie ktory ktora ktore dlaczego ile byl byla bylo \
            byli jest sa jestem bedzie powiedzial powiedziala mowil mowila
            """,
        "da": """
            en et og eller men hvis af til i pa ved for fra med om over som er var vaere har havde jeg mig min mit mine \
            vi os vores du dig din han ham hans hun hende det den de dem deres dette denne disse der hvad hvornar hvor \
            hvem hvilken hvilket hvilke hvorfor hvordan sagde siger ikke at kan ville skulle
            """,
        "sv": """
            en ett och eller men om av till i pa vid for fran med over som ar var vara har hade jag mig min mitt mina \
            vi oss var du dig din han honom hans hon henne det den de dem deras detta denna dessa dar vad nar var vem \
            vilken vilket vilka varfor hur sa sade sager inte att kan skulle
            """,
        "nl": """
            een de het en of maar als van naar in op bij voor uit met over tot door is ben zijn waren ik mij mijn wij \
            we ons onze jij je jou jouw hij hem zij ze haar hun dit dat deze er wat wanneer waar wie welke waarom hoe \
            zei zeggen gezegd niet heb heeft had hebben kan zou
            """,
        "de": """
            ein eine einen einem einer der das den dem des und oder aber wenn von zu zum zur im in am an auf bei fur \
            aus mit uber vor nach ist bin sind waren sein ich mich mir mein meine wir uns unser unsere du dich dir dein \
            er ihn ihm sie ihr es dies diese dieser dieses was wann wo wer wen welche welcher welches warum wie sagte \
            gesagt nicht habe haben hatte hatten kann wurde
            """,
        "fr": """
            un une le la les des du de et ou mais si a au aux en dans sur par pour avec sans vers est suis sont etait \
            etaient etre ai as avons ont avait je me moi mon ma mes nous notre nos tu te toi ton ta tes vous votre vos \
            il elle ils elles lui leur ce cet cette ces ca cela que qui quoi quand ou quel quelle quels quelles \
            pourquoi comment combien dit disait ne pas
            """,
        "es": """
            un una unos unas el la los las lo de del y o pero si a al en sobre por para con sin hacia es soy son era \
            eran ser fue he ha hemos han yo me mi mis nos nuestro nuestra tu te ti tus usted ustedes su sus ella ellos \
            ellas le les este esta esto estos estas ese esa eso que quien cuando donde cual cuales como porque cuanto \
            dijo dije dijimos decir no
            """,
        "pt": """
            um uma uns umas o a os as de do da dos das e ou mas se ao aos em no na nos nas sobre por para com sem ate e \
            sou sao era eram ser foi eu me mim meu minha meus minhas nosso nossa voce voces seu sua seus suas ele ela \
            eles elas lhe este esta isto estes estas esse essa isso que quem quando onde qual quais como porque quanto \
            disse dissemos dizer nao
            """,
        "it": """
            un uno una il lo la i gli le di del della dei delle e ed o ma se a al alla in nel nella su sul sulla per con \
            senza da dal dalla sono era erano essere ho ha abbiamo hanno io mi me mio mia miei noi ci nostro nostra tu \
            ti te tuo tua voi vi lui lei loro questo questa questi queste quello quella che chi cosa quando dove quale \
            quali come perche quanto detto dicevo non
            """,
        "ro": """
            un o unei unui si sau dar daca de la din in pe cu fara pentru despre spre prin este sunt era erau fi fost am \
            ai a au eu ma mi mie meu mea mei noi ne noastra nostru tu te tie tau voi va el ea ei ele lui acest aceasta \
            acesta aceste acel ce cine cand unde care cum cat zis spus spunea nu ca
            """,
        "et": """
            ja voi aga kui et ei kas on oli olid olen oleme olla ma mina mind mulle minu me meie meid meile sa sina sind \
            te teie ta tema teda nad nende see selle seda need neid mis mida millal kus kuhu kes keda milline miks \
            kuidas palju utles utlesin oelda kohta juures peal
            """,
        "fi": """
            ja tai mutta jos etta ei onko on oli olivat olen olemme olla ma mina minua minulle minun me meidan meille sa \
            sina sinun te teidan han hanen he heidan se sen sita ne niiden tama taman tata nama mika mita milloin missa \
            mihin kuka ketka millainen miksi miten kuinka paljon sanoi sanoin sanoa
            """,
        "hu": """
            a az egy es vagy de ha hogy nem se ban ben ba be nak nek rol tol hoz van volt voltak vagyok lenni en engem \
            nekem mi minket nekunk te teged neked ti o ot neki ok oket ez ezt ezek azt azok mit mikor hol hova ki kit \
            melyik milyen miert hogyan mennyi mondta mondtam mondtuk
            """,
        "lt": """
            ir ar arba bet jei kad ne i is iki prie prie su be per apie ant po uz del yra buvo esu esame buti as mane \
            man mano mes mus mums musu tu tave tau tavo jus jums jis ji jo jos jam jai jie jos ju tai tas ta sis si sie \
            ka kas kada kur kaip koks kokia kokie kuris kuri kodel kiek sake sakiau sakeme
            """,
        "lv": """
            un vai bet ja ka ne no uz pie ar bez par pec pirms ir bija esmu esam but es mani man mans mana mes mus mums \
            musu tu tevi tev tavs jus jums vins vina vinam vinai vini tas ta to tie sis si sie ko kas kad kur ka kads \
            kada kadi kurs kura kapec cik teica teicu teicam
            """,
        "mt": """
            u jew imma jekk li il l ta tal fi fil fuq ma mal minn mill ghal ghall dwar bi bil bla hija huwa kien kienet \
            kienu jien jiena tieghi ahna taghna int intom hu hi huma dan din dawn dak x xi meta fejn min liema ghaliex \
            kif kemm qal qalet ghidt mhux
            """,
        "el": """
            ο η το οι τα του της των τον την τους τις ενας μια ενα και η αλλα αν οτι να δεν μη σε στο στη στην στον \
            στους στα απο για με χωρις προς κατα ειναι ειμαι ηταν εχω εχει ειχε εγω με μου εμενα εμεις μας εσυ σου εσεις \
            σας αυτος αυτη αυτο αυτοι αυτα που πως ποτε ποιος ποια ποιο τι γιατι ποσο ειπε ειπα ειπαμε λεει
            """,
        "he": """
            של את על אל עם בלי או אבל אם כי לא כן זה זאת זו אלה אלו אני אותי לי שלי אנחנו אותנו לנו שלנו אתה את אתם שלך \
            הוא אותו לו שלו היא אותה לה שלה הם הן להם שלהם מה מי מתי איפה לאן איך למה מדוע כמה איזה איזו היה היתה היו \
            יש אין אמר אמרה אמרתי אמרנו
            """,
    ].mapValues { Set($0.split(whereSeparator: \.isWhitespace).map { LocalRambleRecallIndex.fold(String($0)) }) }
}
