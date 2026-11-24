# syntax=docker/dockerfile:1
#
# 在官方 ship 沙箱镜像之上补齐「浏览器 + 视频渲染 + 文档渲染」运行环境。
#
# 为什么要这一层：
#   1. HyperFrames / puppeteer 会把 Chrome 下载到 /workspace 缓存目录，
#      但官方 ship 镜像（python:3.13-slim-bookworm）不带图形栈，
#      启动时就会报 `libnspr4.so: cannot open shared object file`（chrome exit 127）。
#      这里装齐 Chromium 的系统依赖、一个系统级 chromium 和 ffmpeg。
#   2. python-docx 只能「写」docx，写完看不到版式。要让 agent 自己检查排版，
#      必须能把 docx / xlsx / pptx 渲染出来，因此补 LibreOffice + 中文字体。
#
# 做法：FROM :origin（官方原版被 tag 过去的那份），产出仍叫 :latest。
#   → bay / config.yaml / AstrBot 侧一律不用改，它们认的还是 latest。
#
# 不变式（改这个文件时请守住）：
#   1. 绝不覆盖 ENTRYPOINT / CMD。官方靠 /app/entrypoint.sh 修 /workspace 权限、
#      再 sudo -u shipyard 降权执行命令；覆盖掉会变成全 root 执行，沙箱隔离失效。
#   2. 不切 USER。官方最终镜像默认 root 启动，运行期由 entrypoint 降权。
#   3. 不删 /etc/sudoers 里 shipyard 的 NOPASSWD，运行期 exec_shell 依赖它。
#   4. 所有 apt install 都带 --no-upgrade：只补缺的包，不顺手升级已装的。
#      否则同一份 Dockerfile 隔一天重建就会产出不同镜像，还会白白重下
#      chromium（80MB+）这种本来就在基座里的东西。

# 基础镜像默认是官方基线，保证在任何机器上都能从零完整复现。
# 带宽紧张时可以只补新层：先把当前定制镜像另存一个 tag 当基座，再
#   docker build --build-arg BASE_IMAGE=...:browser ...
# 这样不会重新下载 chromium / ffmpeg 那 400MB。
ARG BASE_IMAGE=ghcr.io/astrbotdevs/shipyard-neo-ship:origin
FROM ${BASE_IMAGE}

# 可选：换 apt 源（默认官方源，保持镜像在任何机器上可构建）
#   --build-arg APT_MIRROR=mirrors.aliyun.com
ARG APT_MIRROR=

ENV DEBIAN_FRONTEND=noninteractive \
    CHROME_BIN=/usr/bin/chromium \
    PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    FFMPEG_PATH=/usr/bin/ffmpeg \
    SAL_USE_VCLPLUGIN=svp

RUN set -eux; \
    if [ -n "$APT_MIRROR" ]; then \
        for f in /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list; do \
            if [ -f "$f" ]; then \
                sed -i "s|deb.debian.org|$APT_MIRROR|g; s|security.debian.org|$APT_MIRROR|g" "$f"; \
            fi; \
        done; \
    fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends --no-upgrade \
        libnss3 \
        libnspr4 \
        libatk1.0-0 \
        libatk-bridge2.0-0 \
        libatspi2.0-0 \
        libcups2 \
        libdrm2 \
        libgbm1 \
        libxkbcommon0 \
        libxcomposite1 \
        libxdamage1 \
        libxfixes3 \
        libxrandr2 \
        libxshmfence1 \
        libxext6 \
        libxi6 \
        libxtst6 \
        libxss1 \
        libpango-1.0-0 \
        libcairo2 \
        libasound2 \
        libgl1 \
        libglx-mesa0 \
        fonts-liberation \
        fonts-noto-color-emoji \
        ffmpeg \
        chromium \
        ca-certificates \
        procps; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*

# Chrome 在容器里最常见的两种死法，都在默认 flags 里提前规避：
#   - 没有 user namespace / SUID helper 被 no-new-privileges 拦 → 需要 --no-sandbox
#   - Docker 默认 /dev/shm 只有 64MB，渲染大页面会直接崩 → 需要 --disable-dev-shm-usage
# 只影响系统 chromium（/usr/bin/chromium）。puppeteer 自带的 chrome 不读这个文件，
# 那边请在启动参数里自行加同样两个 flag。
RUN set -eux; \
    if [ -d /etc/chromium.d ]; then \
        printf '%s\n' 'CHROMIUM_FLAGS="${CHROMIUM_FLAGS} --no-sandbox --disable-dev-shm-usage"' \
            > /etc/chromium.d/95-shipyard-headless; \
    fi; \
    if [ -x /usr/lib/chromium/chrome-sandbox ]; then chmod 4755 /usr/lib/chromium/chrome-sandbox; fi; \
    fc-cache -f >/dev/null 2>&1 || true

# 文档渲染层：LibreOffice + PDF 位图工具。
#   - 只装 writer / calc / impress 三个组件，且 --no-install-recommends 不拉 JRE。
#     代价是启动时有一句 `failed to launch javaldx` 警告，无害，不影响任何导出格式。
#   - 中文字体不用装：官方 ship 基座自带 Noto Sans CJK 与 Noto Serif CJK
#     （SC/TC/JP/KR 全套，Regular + Bold），黑体和宋体两种字形都覆盖得到。
#     只有换成不含 CJK 字体的基座时才补一个文泉驿兜底——缺字体的后果是满屏方框。
#   - poppler-utils 提供 pdftoppm / pdftotext，构成 docx → pdf → png 的完整链路。
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends --no-upgrade \
        libreoffice-writer \
        libreoffice-calc \
        libreoffice-impress \
        poppler-utils; \
    if [ -z "$(fc-list :lang=zh)" ]; then \
        echo "base image carries no CJK font, installing a fallback"; \
        apt-get install -y --no-install-recommends --no-upgrade fonts-wqy-zenhei; \
    fi; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*; \
    fc-cache -f >/dev/null 2>&1 || true

# 并发安全的转换入口。直接用 soffice 会在第二个并发进程上静默失败，
# 细节和被踩过的坑见脚本头部注释。
COPY lo-convert.sh /usr/local/bin/lo-convert
RUN chmod 0755 /usr/local/bin/lo-convert

# 构建期自检：宁可 build 失败，也不要等到沙箱里 exit 127
RUN set -eux; \
    ffmpeg -version >/dev/null; \
    test -x /usr/bin/chromium; \
    if ldd /usr/lib/chromium/chromium 2>/dev/null | grep -q "not found"; then \
        echo "chromium has unresolved shared libraries:"; \
        ldd /usr/lib/chromium/chromium | grep "not found"; \
        exit 1; \
    fi; \
    soffice --version; \
    if [ -z "$(fc-list :lang=zh)" ]; then \
        echo "no CJK font registered, Chinese documents will render as tofu boxes"; \
        exit 1; \
    fi; \
    python3 -c "open('/tmp/smoke.txt','w',encoding='utf-8').write('office smoke\n\u6c99\u7bb1\u6587\u6863\u6e32\u67d3\u81ea\u68c0\n')"; \
    lo-convert /tmp/smoke.txt /tmp; \
    test -s /tmp/smoke.pdf; \
    pdffonts /tmp/smoke.pdf; \
    if ! pdffonts /tmp/smoke.pdf | grep -qi 'noto\|wenquanyi\|uming'; then \
        echo "CJK font was not embedded into the exported PDF"; \
        exit 1; \
    fi; \
    rm -f /tmp/smoke.txt /tmp/smoke.pdf; \
    echo "ship-browser layer ready: $(ffmpeg -version | head -1)"; \
    echo "ship-office layer ready: $(soffice --version | head -1)"

LABEL org.opencontainers.image.title="shipyard-neo-ship (browser + office layer)" \
      org.opencontainers.image.description="shipyard-neo ship + Chromium runtime deps + ffmpeg + LibreOffice with CJK fonts"
