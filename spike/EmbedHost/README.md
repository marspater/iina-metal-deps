# EmbedHost

A minimal AppKit host that proves mpv can draw into an application-owned
`CAMetalLayer` through the `maclayer` Vulkan context
(`patches/mpv/0001-*.patch`). It is a test tool, not part of the product.

One window, one layer-backed view, libmpv. The host sets `vo=gpu-next`,
`gpu-api=vulkan`, `gpu-context=maclayer` and `wid=<layer pointer>`, and
`display-fps-override` from the window's screen. It runs as an accessory
application in the bottom right corner and never activates itself.

## Build

    PREFIX=/path/to/prefix ./build.sh          # .build/EmbedHost
    PREFIX=/path/to/tsan-prefix ./build.sh --tsan   # .build/EmbedHost-tsan

`PREFIX` holds a libmpv built from the pinned mpv with the patch applied
(`lib/libmpv.dylib`, `include/mpv/client.h`). `OUT` overrides the output
directory.

## Run

    VK_DRIVER_FILES=/opt/homebrew/opt/mesa/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json \
      .build/EmbedHost [--mpv-option=value ...] file [file ...]

Every `--name=value` argument is set on mpv before initialisation, so any mpv
option works, for example:

    --input-ipc-server=/tmp/embedhost.sock --log-file=/tmp/embedhost.log --mute=yes
    --target-colorspace-hint=yes --target-trc=pq --target-prim=bt.2020 --target-peak=1000
    --glsl-shaders=/path/to/shader.glsl

Options can also be changed while it runs, as properties over the IPC socket.

## Driving it

The host answers these script messages, sent over mpv's IPC socket:

| Message | Effect |
|---|---|
| `spike-resize <width> <height>` | Set the content size, in points |
| `spike-resize-loop on\|off` | Resize continuously, 30 times a second |
| `spike-report` | Print window number, content size, scale, layer bounds and `drawableSize` |
| `spike-quit` | Shut down (mpv's own `quit` works too) |

    echo '{"command":["script-message","spike-resize","1280","720"]}' | nc -U /tmp/embedhost.sock

## Output

On standard error, one line per change of the layer's presentation state:

    layer-state: pixelFormat=94 colorspace=kCGColorSpaceITUR_2100_PQ edr=on edrMetadata=... cause=colorspace

`pixelFormat` is the raw `MTLPixelFormat` value (94 is `bgr10a2Unorm`).
The layer turns its extended-dynamic-range flag on whenever its colour space
uses the PQ or HLG transfer function, whatever value is written to the flag.

## Sanitizers

    TSAN_OPTIONS=halt_on_error=0 \
    DYLD_INSERT_LIBRARIES=/Applications/Xcode.app/Contents/Developer/usr/lib/libMainThreadChecker.dylib \
      .build/EmbedHost-tsan file

Set `DYLD_INSERT_LIBRARIES` on the host's own command line: a `/bin/bash` or
`/bin/sh` wrapper in between strips `DYLD_*` variables. For Thread Sanitizer
to see into mpv, build libmpv and libplacebo with `-Db_sanitize=thread`.
