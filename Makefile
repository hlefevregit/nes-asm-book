SRC  := $(wildcard src/*.asm)
OBJ  := $(SRC:src/%.asm=build/%.o)

nes: $(OBJ)
	ld -o $@ $(OBJ)

build/%.o: src/%.asm src/macros.inc | build
	nasm -f elf64 -g -F dwarf -I src/ -o $@ $<

build:
	mkdir -p build

clean:
	rm -rf build nes

.PHONY: clean
