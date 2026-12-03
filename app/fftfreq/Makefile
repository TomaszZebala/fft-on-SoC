# Natywnie (test offline na PC):  make
# Cross (SDK PetaLinux):          source <sdk>/environment-setup-cortexa9t2hf-neon-xilinx-linux-gnueabi && make
# W recipe PetaLinux zmienne CC/CFLAGS/LDFLAGS przychodza z Yocto.

APP     = fftfreq
CC     ?= gcc
CFLAGS += -O2 -Wall -Wextra
LDLIBS += -lm

all: $(APP)

$(APP): fftfreq.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< $(LDLIBS)

clean:
	rm -f $(APP)

.PHONY: all clean
