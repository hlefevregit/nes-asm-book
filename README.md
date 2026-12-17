# nes-asm — émulateur NES en assembleur x86-64

Code source complet du book « Écrire un émulateur NES en assembleur x86-64 ».
NASM, Linux x86-64, aucune bibliothèque : X11 parlé à la main, son en PCM sur stdout.

    make
    ./nes jeu.nes                                              # sans son
    ./nes jeu.nes | aplay -q -f S16_LE -r 44100 -c 1 -B 50000  # avec son
    ./nes --nestest nestest.nes > trace.log                    # test du CPU

Touches : flèches, X = A, Z = B, Entrée = Start, Maj droite = Select, Échap = quitter.
Mappers : 0 (NROM), 1 (MMC1), 2 (UxROM), 4 (MMC3).
