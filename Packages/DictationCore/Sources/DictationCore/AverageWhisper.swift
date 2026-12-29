/// What whispers have in common, for somebody who has just whispered here for the first time.
///
/// Beside loud colleagues the English model writes down whoever it hears. Led by a voice it
/// follows that one, and a whisper is so unlike people talking that anybody's whisper leads it
/// nearly as well as the person's own.
///
/// The mean of 73 readers of LibriSpeech (test-clean and test-other, CC BY 4.0), whose speech a
/// program had turned into whispers, heard by a MacBook's three microphones and aimed. It is
/// nobody's voice.
enum AverageWhisper {
    /// A voice mark like those of `VoiceLockProfile`, length 1.
    static let voice: [Float] = SpeakerClustering.l2Normalize(tenThousandths.map(Float.init)) ?? []

    private static let tenThousandths: [Int16] = [
        86, -401, -858, -1222, 568, -643, -197, 702, 61, -242, 569, 142, -731, -124, -868, -9,
        -528, -515, -631, 385, 483, -741, 1048, -72, 718, -287, 475, -23, -438, 1092, 1639, -1008,
        -448, 1037, 866, -312, -217, 760, -581, -391, -176, 554, -709, -752, -546, 552, 921, -394,
        1092, 131, -2, -751, 330, 44, -1068, 656, 172, -992, -513, 1119, 1055, 716, -509, 174,
        359, 2166, -739, -551, 435, 400, 360, 980, -24, -514, 509, 503, -161, 66, -153, -862,
        -139, -874, 353, -560, 268, -185, -1040, -568, 268, 234, 459, 386, 407, 972, 928, -271,
        -295, 349, 148, -931, 583, -304, 1190, 585, 462, -680, -664, 565, 429, -146, 432, 216,
        -433, 486, -614, -293, -9, -150, -1016, 491, -535, -151, 552, -1066, 505, 1766, 784, 230,
        -645, 851, -20, -79, 319, 384, -147, -530, 144, 385, 552, 1118, 54, 1039, -88, 255,
        -805, -527, 504, -11, 926, 387, 187, 120, -256, 512, -78, 971, -527, 488, -62, -53,
        186, -547, -799, -372, -614, -511, 310, 721, -91, -771, -431, 242, 3, -336, 230, -1197,
        386, -1048, -740, 593, -1003, -462, -426, 738, 59, -1319, -8, 1151, 429, 202, -414, 436,
        359, -330, -983, 432, -103, -759, 317, -188, -333, -455, -7, 694, -539, -374, -124, -414,
        141, -278, 133, -16, 269, 355, -755, 32, 22, 527, 322, 913, -608, 55, -23, 701,
        -462, -1154, 954, -1109, 450, -1396, -102, -301, 707, 432, 704, 973, -514, 264, 988, 666,
        -1289, -682, 505, 692, -621, -607, 1014, -56, -389, -553, 216, 145, 632, -390, 1132, 135
    ]
}
