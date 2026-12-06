| GPU case | result | outcome | renderer | seconds |
|---|---|---|---|---|
| watchdog | PASS | fallback by its test file: the text login, then the greeter in software drew | - | 113 |
| vmware | FAIL | fallback: vmwgfx refuses QEMU's device and leaves no picture; the display fallback restarted into nomodeset and the greeter drew on the firmware's framebuffer; after the retry, boot 3 (standard VGA, the software set) drew | - | 265 |
| login-fallback | PASS | fallback: greetd failed, then a hung greeter: Simurvan's text login took tty1 both times | - | 65 |
| gles2 | FAIL | fallback: no OpenGL ES 3.0 (Mesa's override): the text login said so; the next boot, nomodeset, drew the greeter and the desktop on the firmware's framebuffer | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) | 356 |
| std | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: bochs-drm 0x1234:0x1111 | 26 |
| virtio-vga | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card1; GPU: virtio-pci 0x1af4:0x1050 | 38 |
| virtio-gpu-pci | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: virtio-pci 0x1af4:0x1050 | 38 |
| qxl-vga | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card1; GPU: qxl 0x1b36:0x0100 | 26 |
| bochs-display | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: bochs-drm 0x1234:0x1111 | 27 |
| ramfb | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: simple-framebuffer | 25 |
