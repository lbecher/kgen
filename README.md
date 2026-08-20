# Gerador da imagem SC2 / S905X4

`make image` executa o fluxo completo: baixa o Linux 7.2, confirma o SHA-256,
aplica o patch SC2, compila o kernel ARM64 e o DTB, gera RPMs, cria um rootfs
openSUSE Tumbleweed aarch64 e produz uma imagem com o layout devmfc.

```bash
cd ../kgen
make image
```

A imagem resultante fica em `output/s905x4-sc2-opensuse-tumbleweed-7.2.0.img`.
O Makefile preserva os primeiros 16 MiB da imagem devmfc, necessários para o
bootstrap Amlogic, e recria `BOOT` (FAT32, 256 MiB) e `ROOTFS` (ext4, 773 MiB).

Pré-requisitos no host: compilador `aarch64-linux-gnu-`, ferramentas RPM,
`podman`, `curl`, `patch`, `cpio`, `mkfs.vfat`, `mkfs.ext4` e `sfdisk`. O
container Debian usado para gravar a FAT instala `mtools` temporariamente.

Se a imagem devmfc estiver em outro local, informe-o explicitamente:

```bash
make image DEVMFC_IMAGE=/caminho/para/devmfc.img
```

Use `make packages`, `make rootfs` e `make verify` para as etapas individuais.
`make clean` remove somente `work/` e `output/` deste diretório.
