# docker-composes

两种部署方式，**二选一**（两边服务名与 `container_name` 完全相同，同时启动会抢同名容器和端口）：

- **拆分**：`astrbot/`、`shipyard-neo/`、`napcat/` 各自一个 compose 项目，可以单独升级、单独重启；
- **联合**：`universe/` 里一个 compose 起全部，数据目录自包含，适合单机自用或整体迁移。

两者共用同一张外部网络 `ans-network`，容器间用主机名直连。

```
docker-composes/
├── astrbot/                  # 方式 A：拆分部署
│   ├── docker-compose.yml    # 机器人主体 + WebUI
│   └── data/                 # 首次启动后生成（挂到容器 /AstrBot/data）
├── shipyard-neo/
│   ├── docker-compose.yml    # Bay（控制面）+ Gull（共用 Chromium）
│   ├── config.yaml           # Bay 运行配置
│   ├── bay-data/             # bay.db + credentials.json，必须留
│   └── bay-cargos/           # 沙箱 /workspace 落盘位置，必须留
├── napcat/                   # 可选：QQ 协议端，不用 QQ 就不用起
│   ├── docker-compose.yml
│   ├── .env                  # 由 .env.example 复制，必须填 WEBUI_TOKEN
│   └── data/                 # qq 登录态 / config / plugins，删了要重新扫码
└── universe/                 # 方式 B：联合部署，一条命令起全部
    ├── docker-compose.yml
    ├── .env.example          # 复制成 .env，填 WEBUI_TOKEN
    ├── astrbot/data/
    ├── shipyard-neo/
    │   ├── config.yaml       # 独立副本，与上面那份不自动同步
    │   ├── bay-data/
    │   └── bay-cargos/
    └── napcat/data/{qq,config,plugins}
```

## 放到目标机器

这套文件本身不含任何本机信息：**所有绑定路径都相对 compose 文件所在目录**，没有绝对路径、没有用户名、不假设宿主是 Linux 还是 Windows（也没挂 `/etc/localtime` 这类平台相关文件）。把 `docker-composes/` 整个目录原样拷到任意一台有 Docker 的机器上，进入对应子目录 `docker compose up -d` 即可。

拆分版唯一的结构要求：`astrbot/` 与 `shipyard-neo/` 保持同级——AstrBot 要只读挂载 `../shipyard-neo/bay-data` 去读凭证。`napcat/` 与两者都无路径依赖，纯粹靠 `ans-network` 的主机名通信，放哪都行。联合版（`universe/`）没有这个限制，它内部路径自洽。

```bash
rsync -a docker-composes/ <user>@<host>:<目标目录>/
```

注意 bind mount 是由 **Docker 守护进程所在的那台机器**解析的：如果你在 A 机器用 `DOCKER_HOST` 连 B 机器的守护进程，`./data`、`./bay-data`、`./bay-cargos` 会落在 **B** 上，A 上的同名目录不会上传。所以文件得先放到守护进程那台机器上。

跨平台的三个已知差异：

- **Compose 版本**：文件用了顶层 `name:` 和 `profiles:`，需要 Compose v2.20+；
- **SELinux enforcing 的主机**（Fedora / RHEL / CentOS）：需要给 bind mount 补 `:z`（例如 `./bay-data:/app/data:z`），否则容器读不到文件；非 SELinux 平台会忽略这个标记，加不加都行；
- **Docker socket 路径**：rootless Docker 不是 `/var/run/docker.sock`，用 `DOCKER_SOCK` 覆盖。

下文命令都在 Docker 守护进程所在的主机上执行。

## 可覆盖的变量

所有可变量都有默认值，不设置也能跑；需要时用环境变量（shell `export` 或同目录 `.env`）覆盖：

| 变量 | 默认值 | 作用 |
|---|---|---|
| `TZ` | `Asia/Shanghai` | 所有容器的时区；shell 里已 `export TZ` 则自动跟随 |
| `ASTRBOT_PORT` | `6185` | WebUI 映射到宿主机的端口（端口冲突时改） |
| `BAY_BIND` | `127.0.0.1` | Bay 8114 绑定的宿主地址，改成 `0.0.0.0` 才允许外部访问 |
| `DOCKER_SOCK` | `/var/run/docker.sock` | Bay 用的 Docker socket 路径（rootless 环境不是这个） |
| `WEBUI_TOKEN` | **无，必填** | NapCat WebUI 的登录口令；拆分版写在 `napcat/.env`，联合版写在 `universe/.env` |
| `NAPCAT_WEBUI_BIND` | `127.0.0.1` | NapCat 6099 绑定的宿主地址 |
| `NAPCAT_WEBUI_PORT` | `6099` | NapCat WebUI 的宿主端口 |
| `NAPCAT_MODE` | `astrbot` | 首次启动生成的 OneBot 配置模板（只在无配置时生效） |
| `ONEBOT_URL` | 空 | 仅当 `NAPCAT_MODE=reverse_ws` 时使用，形如 `ws://astrbot:6199/ws` |
| `QQ_ACCOUNT` | 空 | 可选，直接指定登录的 QQ 号，跳过账号选择 |
| `NAPCAT_UID` / `NAPCAT_GID` | `0` / `0` | QQ 客户端在容器内的运行 UID/GID |

`cargo.host_root_path` 故意没做成变量：它属于 Bay 的应用配置，且**默认应保持 `null`**（自动探测），理由见「已知边界」第 4 条。

## 拆分 vs 联合怎么选

| | 拆分（默认） | 联合（`universe/`） |
|---|---|---|
| 升级 | 每个目录独立 `pull && up -d`，互不影响 | `docker compose pull && up -d` 一起走；只想动一个服务时 `docker compose up -d --no-deps bay` |
| 迁移 | 需保持 `astrbot/` 与 `shipyard-neo/` 同级 | 拷 `universe/` 一个目录即可 |
| 变量入口 | 每个目录一个 `.env` | 一个 `.env` |
| 适合 | 长期维护、要单独重启或回滚某个服务 | 单机自用、一条命令起全、换机器整体搬 |

两者的共同点：只用官方镜像，不 build、不改上游代码，自动更新链路完整；跨服务通信一律靠 `ans-network` 的主机名，不用 `depends_on`——它只管启动先后、不等服务就绪，反而会掩盖真实依赖（网络必须先存在、Bay 必须先就绪）。

## 联合部署（universe/，一条命令）

四个服务定义在同一个 compose 项目（`name: ans`）里，共享 `ans-network`，数据全部落在 `universe/` 目录下，整个目录拷走即可迁移。

```bash
# 前置：网络若还没建（拆分版已经建过就跳过这行）
docker network inspect ans-network >/dev/null 2>&1 || docker network create ans-network

cd docker-composes/universe
# 数据目录（已存在时无副作用）。用 git 拿到的副本不会带空目录，这步别省：
# 靠 Docker 自动创建的话目录属主是 root，之后宿主上手工看文件不方便。
mkdir -p astrbot/data shipyard-neo/bay-data shipyard-neo/bay-cargos \
         napcat/data/qq napcat/data/config napcat/data/plugins

cp .env.example .env
# 填 WEBUI_TOKEN，生成一个：
#   openssl rand -hex 24
docker compose up -d
docker compose ps
```

`WEBUI_TOKEN` 是整个文件里唯一的必填项（`${WEBUI_TOKEN:?}`）。不想用 QQ 就把它留空并跳过 NapCat：

```bash
docker compose up -d bay gull-service astrbot
```

数据落点（目录都已建好，`.gitignore` 已忽略内容）：

| 宿主机路径 | 容器内 | 内容 |
|---|---|---|
| `universe/astrbot/data` | `/AstrBot/data` | 配置、插件、技能、会话 |
| `universe/shipyard-neo/bay-data` | `/app/data` | `bay.db` + `credentials.json` |
| `universe/shipyard-neo/bay-cargos` | `/var/lib/bay/cargos`、gull 的 `/cargos` | 沙箱 `/workspace` |
| `universe/napcat/data/qq` | `/app/.config/QQ` | QQ 登录态 |
| `universe/napcat/data/config` | `/app/napcat/config` | OneBot / WebUI 配置 |
| `universe/napcat/data/plugins` | `/app/napcat/plugins` | 插件 |

几个和拆分版不同的地方：

- **gull 默认启动**，不再挂在 `profiles` 下（联合版的目的就是一次起全）。不用浏览器自动化时按上面的方式挑服务起，或者把该服务整段注释掉；
- **`config.yaml` 是独立副本**（`universe/shipyard-neo/config.yaml`），和 `../shipyard-neo/config.yaml` 不会自动同步，改配置时注意改的是哪一份；
- **`universe/.env` 是唯一的变量入口**，不像拆分版那样每个目录一个 `.env`。

从拆分版切过来：先 `docker compose down` 停掉旧栈（在各自目录里），把 `astrbot/data`、`shipyard-neo/bay-data`、`shipyard-neo/bay-cargos`、`napcat/data/*` 的内容分别拷进对应新目录，再起联合版。cargo 目录名（`bay-cargo-<id>`）不要改，Bay 靠名字重新拼路径。

## 拆分部署（逐个起）

### 0. 一次性建网络

```bash
docker network inspect ans-network >/dev/null 2>&1 || docker network create ans-network
```

### 1. 先起沙箱侧

```bash
cd docker-composes/shipyard-neo
mkdir -p bay-data bay-cargos        # 预先建成当前用户所有，避免由 Docker 以 root 创建

docker compose up -d                     # 只起 bay（不用浏览器能力）
# 或者
docker compose --profile browser up -d   # 起 bay + gull（要用浏览器能力，见下文专节）

docker compose logs -f bay
```

首启会做三件事：建库 `bay-data/bay.db`、生成 API Key 写进 `bay-data/credentials.json`、初始化 `bay-cargos/`。

`gull-service` 挂在 `browser` profile 下（`docker-compose.yml:24`），所以不带 `--profile browser` 时它不会被创建。只想让它在自己机器上常驻，把那一行 `profiles: ["browser"]` 删掉即可。

### 2. 再起 AstrBot

```bash
cd docker-composes/astrbot
mkdir -p data
docker compose up -d
docker compose logs -f astrbot
```

### 3. 打开 WebUI 配沙箱

`http://<宿主IP>:6185` → 配置 → 其他配置 → 计算机使用（Computer Use）：

| 配置项 | 值 |
|---|---|
| 运行时 | `sandbox` |
| Booter | `shipyard_neo` |
| Endpoint | `http://bay:8114` |
| Access Token | **留空**（容器里挂了 `/bay-data`，会自动读 `credentials.json`） |
| Profile | 不用浏览器填 `python-default`；要用浏览器填 `browser-python`（见下一节） |
| TTL | `0`（见下面「已知边界」第 1 条，建议关掉 TTL 交给空闲回收） |

Endpoint 必须写容器名 `bay`，不能写 `127.0.0.1:8114`——AstrBot 是从自己容器里发起请求的，回环地址指向它自己。

保存后不应该出现红色告警。若提示找不到凭证，先确认 `shipyard-neo/bay-data/credentials.json` 存在。

### 4. 可选：启用浏览器能力

三个条件必须同时满足，缺一个浏览器工具就用不了：

**① gull 容器在跑**

```bash
cd docker-composes/shipyard-neo
docker compose --profile browser up -d

# 确认容器起来了（compose ps 默认不显示未启用 profile 的服务，用这个更准）
docker ps --filter name=bay-gull --format '{{.Names}} {{.Status}}'
```

**② 后台 Profile 填 `browser-python`**

`shipyard_neo_profile` 的默认值是 `python-default`（`astrbot/core/config/default.py:193`）。只要它非空，AstrBot 就直接用，不会走自动选择；于是拿到的是纯 Python 沙箱，capabilities 里没有 `browser`，主 Agent 就不注册浏览器工具。

留空也可以——`_resolve_profile()` 会按「含 browser 优先、能力数更多」挑，`browser-python` 有 4 项能力，胜出——但显式填更可控。

> 一个很隐蔽的坑：**第一轮对话有浏览器工具，第二轮反而没了。** 首次请求时沙箱还没建，`session_booter` 里没有缓存，AstrBot 拿不到 capabilities，就保守地把三个浏览器工具全挂上（`astrbot/core/astr_main_agent/computer_use.py:208-214`）；第二轮 booter 已在缓存里，capabilities 读出来是 `python-default`，浏览器工具就被撤掉了。遇到「刚才还能用、现在没了」，先回来检查这一项。

**③ TTL 设 `0`**

浏览器自动化容易跑过一小时，而 TTL 到期会连工作区一起删（「已知边界」第 1 条）。

**如果 Profile 选对了但 gull 没起**：建箱仍然成功，Bay 只在真正执行 browser 能力时才连 gull（`pkgs/bay/app/router/capability/capability.py:271-277`），所以是第一次浏览器调用才报错。补起 gull 后**不需要重启 bay**，下一个请求自己就通了。

**验证**

```bash
# gull 自身健康（healthy / degraded / unhealthy）
docker exec bay-gull python -c "import urllib.request;print(urllib.request.urlopen('http://localhost:8115/health').read().decode())"

# Bay 是否识别到共用浏览器，应输出 shared_gull.enabled endpoint=http://gull-service:8115
docker logs bay 2>&1 | grep shared_gull
```

浏览器的 profile 目录在 `/workspace/.browser/profile/`，跟着 cargo 走，所以同一工作区里的登录态能跨 session 保留；但沙箱重建后 cargo 换了新的，登录态同样会丢（同一个「已知边界」第 2 条）。

### 4.1 可选：让沙箱自带 Chromium、ffmpeg 与 LibreOffice（自建 ship 镜像）

上一节的 gull 解决的是「Bay 的 browser 能力」。如果你只是想让模型在沙箱里用 `exec_shell` 自己跑无头浏览器（截图、点击自动化、HyperFrames 渲染），**不需要 gull**，需要的是 ship 镜像里有图形库和编码器——官方镜像没有，Chrome 会以 `exit 127 / libnspr4.so: cannot open shared object file` 直接退出，`ffmpeg` 也不存在。

`ship-image/Dockerfile` 就是这一层：`FROM ...:origin`，装上 Chromium 全套系统依赖、系统 chromium 本体和 ffmpeg，产出仍叫 `:latest`，所以 bay、`config.yaml`、AstrBot 侧一个字段都不用改。

同一层还装了 **LibreOffice + poppler-utils**，用来解决「为什么 agent 只会盲写 docx」：`python-docx` 能生成文件，但看不到版式，写出来的分页、表格宽度、字体回退全靠猜。装完之后 `docx → pdf → png` 这条链路在沙箱里是通的，模型可以自己渲染出来看一眼再改。

中文字体不用额外装：官方基座已经带 Noto Sans CJK 和 Noto Serif CJK（SC/TC/JP/KR 全套，Regular + Bold），黑体和宋体两种字形都有，所以 `python-docx` 里写 `SimSun` / `SimHei` 能正常回退，不会变方框。Dockerfile 里留了一个防御分支：万一换到不含 CJK 字体的基座，会自动补一个文泉驿。

```bash
lo-convert report.docx /workspace/out          # docx/pptx/xlsx → pdf（并发安全）
pdftoppm -r 144 -png /workspace/out/report.pdf /workspace/out/page   # pdf → page-1.png ...
pdftotext /workspace/out/report.pdf -          # 校验文字有没有丢
```

```bash
cd docker-composes/shipyard-neo
./build-ship-image.sh                                # 依赖库 + chromium + ffmpeg + office
APT_MIRROR=mirrors.aliyun.com ./build-ship-image.sh   # 国内换 apt 源加速
```

脚本只做两件事：

| 步骤 | 命令 | 为什么 |
|---|---|---|
| 备份基线 | `docker tag ...:latest ...:origin` | 只在 `origin` 不存在时执行，避免第二次构建把定制版当成基线 |
| 构建 | `docker build -f ship-image/Dockerfile -t ...:latest ship-image` | 上下文里只有一个 Dockerfile，不会把 `bay-cargos` 传给守护进程 |

**验证**

```bash
docker run --rm --entrypoint /bin/sh ghcr.io/astrbotdevs/shipyard-neo-ship:latest -c \
  'ffmpeg -version | head -1; /usr/bin/chromium --version; ldd /usr/lib/chromium/chromium | grep -c "not found"'
```

最后一行应为 `0`。之后在沙箱里 `exec_shell` 跑 `chromium --version`、`ffmpeg -version` 都应直接可用。

```bash
docker run --rm --entrypoint /bin/sh ghcr.io/astrbotdevs/shipyard-neo-ship:latest -c \
  'soffice --version; echo "CJK fonts: $(fc-list :lang=zh | wc -l)"; command -v lo-convert pdftoppm'
```

`fc-list :lang=zh` 应输出 30 条左右（4 个 `.ttc` 里拆出的 Noto Sans/Serif CJK 各语言变体）。中文能不能正确落到 PDF 里，构建期自检已经验过：build 成功即代表「中文文本渲染成 PDF 后确实嵌入了 Noto CJK 字体」，找不到字体那一层会直接 fail。

**七个注意点**

- 这一层**不参与 Bay 的 browser 路由**：`capability.py:161-167` 只认 `gull` 类型的端点，`ShipAdapter` 也没有 `exec_browser`。要用 Bay 的浏览器工具仍需要 gull，两者可以并存。
- `image_pull_policy: if_not_present` 表示本地有镜像就不拉。但**不要对 `:latest` 执行 `docker pull`**，那会把定制层覆盖回官方版；真要升级，先 `docker pull ...:origin`，再重跑构建脚本。
- puppeteer / HyperFrames 自带的 chrome 不读 `/etc/chromium.d`，启动参数里自己带 `--no-sandbox --disable-dev-shm-usage`（容器内 `/dev/shm` 只有 64MB）。
- **转换 office 文档一律走 `lo-convert`，不要直接调 `soffice`**。两个 `soffice` 进程共用同一个 user profile 时，第二个会直接退出、不产出任何文件，而且退出码还是 0 — 并发批量转换时表现为「随机丢文件」。`lo-convert` 每次调用开一个临时 profile，实测并发两路时直接调 `soffice` 的第二个目录是空的（`o1:1 o2:0`），换 `lo-convert` 才正常。
- 启动时那句 `Warning: failed to launch javaldx - java may not function correctly` 可以忽略，PDF 导出不依赖 Java。装 `default-jre-headless` 能让它消失，但那要多 100MB，不值。
- 体积约 +1GB（chromium ~400MB + ffmpeg + LibreOffice 271MB；字体基座自带，不额外占）。
- 带宽差时可以只补新层：`docker tag ...:latest ...:browser` 存一份当前镜像当基座，再 `BASE_IMAGE=...:browser ./build-ship-image.sh`。否则每次重建都要把 chromium 那 400MB 重新下一遍。所有 `apt install` 都带 `--no-upgrade`，不会顺手升级基座里已有的包。

### 4.2 在 GitHub Actions 里构建（带宽差时用这个）

上一节在本地构建，问题是这台机器的出口只有 ~200KB/s，全量要 40 分钟、增量也要 11 分钟。runner 在海外，拉 `deb.debian.org` 是满速的，所以把构建搬到 CI 更实际。

工作流在 `.github/workflows/build-ship-image.yml`，产物：

```
ghcr.io/iicemeta/astrbot-ans-clf-ship:latest      # clf = chromium + libreoffice + ffmpeg
ghcr.io/iicemeta/astrbot-ans-clf-ship:sha-abc1234 # 按提交追溯用
```

触发方式：改 `shipyard-neo/ship-image/**` 推到 `master`，或在 Actions 页面手动 `Run workflow`（可覆盖基础镜像）。

**三个容易卡住的点**

- CI 里基础镜像必须是 `ghcr.io/astrbotdevs/shipyard-neo-ship:latest`，**不能是 `:origin`**。`origin` 只是本地 `docker tag` 出来的名字，远端不存在（实测匿名请求返回 404）。workflow 用 `--build-arg BASE_IMAGE=` 覆盖了 Dockerfile 的默认值。
- 官方这个包匿名可拉（实测 200），所以 CI 不需要为它配 secret；推送自己那份才需要 `GITHUB_TOKEN`，权限是 `packages: write`。
- **第一次推送后包是 private**，要在 `github.com/users/iicemeta/packages` → 该包 → Package settings 里改成 public，否则别的机器 `docker pull` 会 401。仓库是 public 不代表 package 自动 public。

**换到远端镜像**

```bash
docker pull ghcr.io/iicemeta/astrbot-ans-clf-ship:latest
```

然后把 `shipyard-neo/config.yaml` 里三处 `image:`（第 106、125、146 行左右）指向它。`image_pull_policy: if_not_present` 意味着本地有了就不会再拉，升级得手动 pull 一次。

### 5. 可选：起 NapCat（要用 QQ 才需要）

```bash
cd docker-composes/napcat
cp .env.example .env
sed -i "s|^WEBUI_TOKEN=.*|WEBUI_TOKEN=$(openssl rand -hex 24)|" .env   # 或手工填
docker compose up -d
docker compose logs -f napcat     # 登录二维码就在日志里
```

细节（登录、反向 WS、掉线重连、数据目录）见文末「NapCat」一节。

## 端口与访问

| 端口 | 绑定位置 | 用途 | 怎么访问 |
|---|---|---|---|
| 6185 | `0.0.0.0`（可用 `ASTRBOT_PORT` 改宿主机端口） | AstrBot WebUI | `http://<宿主IP>:6185`，需安全组/防火墙放行；建议前面挂反代 + HTTPS |
| 8114 | `127.0.0.1`（可用 `BAY_BIND` 改） | Bay API，仅供调试 | `ssh -L 8114:127.0.0.1:8114 <宿主>`，或 `docker exec bay curl ...` |
| 6099 | `127.0.0.1`（可用 `NAPCAT_WEBUI_BIND` / `NAPCAT_WEBUI_PORT` 改） | NapCat WebUI | `ssh -L 6099:127.0.0.1:6099 <宿主>` 后开 `http://127.0.0.1:6099/webui` |
| 6199 | 未映射 | OneBot v11 WS | NapCat 走 `astrbot:6199`，不需要宿主机端口 |
| 3000 / 3001 | 未映射 | NapCat 正向 HTTP / WS | 本编排用反向连接，用不到；要改用正向再自己放开 |
| 沙箱端口 | 不映射 | Ship / Gull | 只在 `ans-network` 内部互通 |

8114 只绑回环是刻意的：Bay 的 API Key 就是唯一鉴权，没必要暴露到公网。AstrBot 用 `http://bay:8114` 走容器网络，跟这个映射无关。

**6185 是这套部署唯一对公网开放的端口，先改密码再放行。** AstrBot 内置默认账号 `astrbot` / `astrbot`（`astrbot/core/utils/auth_password.py:16`），初始口令没改就等于把机器人后台交给全网。建议顺序：先 `ssh -L 6185:127.0.0.1:6185` 进后台改掉强口令，再开安全组；有条件直接前置反代 + HTTPS + 访问控制。

## 验证

以下命令都在 Docker 守护进程所在的主机上执行。通过 `DOCKER_HOST` 远程操作时 `docker exec` / `docker inspect` 一样可用，但**不要**用 `curl http://127.0.0.1:8114` —— 那查的是发起命令那台机器自己的回环。

```bash
# Bay 存活（容器内自检，不依赖端口映射）
docker exec bay curl -sf http://localhost:8114/health

# 各容器是否在同一张网里（拆分版：astrbot bay napcat；联合版另有 bay-gull）
docker network inspect ans-network --format '{{range .Containers}}{{.Name}} {{end}}'

# 反向连通性：Bay 容器内能否解析并访问 astrbot
docker exec bay curl -sf -o /dev/null -w '%{http_code}\n' http://astrbot:6185

# Bay 是否拿到 docker socket（拿不到就建不了沙箱）
docker exec bay ls -l /var/run/docker.sock
```

然后在 WebUI 里对机器人说一句「用 shell 执行 `pwd && ls -la`」。成功时容器列表里会多出一个 `ship-xxxx`，`bay-cargos/` 下会多一个目录。

## 升级

```bash
# 拆分版：在 astrbot/、shipyard-neo/、napcat/ 各自目录里分别执行
docker compose pull && docker compose up -d

# 联合版：一条命令升级全部（只想动一个服务时加 --no-deps）
cd universe && docker compose pull && docker compose up -d
```

镜像缓存在守护进程所在主机上，跟你在哪台机器敲命令无关。Bay 的 `image_pull_policy` 设成了 `if_not_present`，建沙箱不会每次去拉 Ship 镜像；想让沙箱镜像也跟着升级，额外执行一次：

```bash
docker pull ghcr.io/astrbotdevs/shipyard-neo-ship:latest
docker pull ghcr.io/astrbotdevs/shipyard-neo-gull:latest
```

已在运行的沙箱用的是旧镜像，要换新镜像得让沙箱重建（TTL 到期或手动删）。NapCat 拉新镜像后登录态不会丢（在 `data/qq/` 里），但 OneBot 配置若有 schema 变更，需要去 WebUI 核对一眼。

## 已知边界（不是配置能解决的）

1. **TTL 到期会连工作区一起删。** AstrBot 侧没有续期逻辑，`shipyard_neo_ttl` 到点后 Bay 的 GC 会销毁 sandbox 并级联删除托管 cargo，`/workspace` 变空。所以后台里把 TTL 设成 `0`（Bay 语义为「不因 TTL 过期」），靠 profile 的 `idle_timeout: 1800` 回收算力——空闲回收只销毁 session，不动 cargo。
2. **重建沙箱等于换新工作区。** AstrBot 的 `create_sandbox` 只传 profile 和 ttl，不带 `cargo_id`，Bay 就会建托管 cargo，删沙箱时级联删掉。重建发生在探活失败、AstrBot 重启、TTL 过期这几种情况。想跨重启保留数据，需要 AstrBot 支持外部 cargo，属于上游改动。
3. **`bay-data` / `bay-cargos` 必须留在宿主机磁盘。** 这两个目录被删 = 元数据 + 凭证 + 全部工作区一起没。别把它们放 tmpfs 或容器可写层。
4. **profile 的 `env` 里不要写带冒号的值。** Bay 用 `:` 把 `profile.env` 拼成 `BAY_PROFILE_ENV`（`pkgs/bay/app/drivers/docker/docker.py:303`），Ship 的 `entrypoint.sh:14` 再按 `:` 拆开写进 `/workspace/.bay_env.sh`，而这个文件在每条 shell / python 前都会被 source。所以 `SOME_URL=https://...` 会被截断成 `SOME_URL=https`，并反过来覆盖容器里正确的值。当前配置只放了 `TZ`，不受影响；要加 HTTP 代理请用 `config.yaml` 顶层的 `proxy` 段（Bay 有自己的注入通道），别塞进 `profile.env`。沙箱内的 pip 用镜像默认的官方源，不做替换。
5. **cargo 目录要靠宿主机路径 bind 进沙箱。** Bay 自己只看到容器内路径 `/var/lib/bay/cargos`，但它要交给 Docker 的是**宿主机**上的绝对路径。标准 Linux 宿主机上 Bay 会读 `/proc/self/mountinfo` 自动探测，所以 `host_root_path: null` 在任何机器上都成立。只有 rootless Docker、DinD（里面再套一层）、或路径经过额外映射时探测才会失准，症状是**沙箱里 `/workspace` 为空且不报错**。这种情况下填写的值因部署位置而异，先查再填：

   ```bash
   docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/bay/cargos"}}{{.Source}}{{end}}{{end}}' bay
   ```

   把输出（宿主机上那个 `bay-cargos` 的绝对路径）写进 `config.yaml` 的 `cargo.host_root_path`，然后 `docker compose restart bay`。

   **开了浏览器能力时这条更不能忽略。** 探测失败时 cargo 会退化成 Docker named volume，`./bay-cargos` 变成空目录，而 gull 是按 `/cargos/bay-cargo-<cargo_id>` 去读写工作区的（`pkgs/gull/app/main.py:43-60`），于是截图、文件上传、浏览器 profile（cookie / 登录态）全部落不到工作区——沙箱本身照常能跑，只是浏览器数据每次都是空的。Bay 的驱动注释也点明了 bind 模式正是为这种共用浏览器部署准备的（`pkgs/bay/app/drivers/docker/docker.py:541-545`）。
6. **Bay 持有 docker.sock（读写）。** 这是它创建沙箱容器的必要权限，等价于宿主机 root。这张网里别放不可信的容器。
7. **凭证自动发现依赖 AstrBot 以 root 运行。** `credentials.json` 由 Bay 写成 `0600`、属主 root；当前 `soulter/astrbot` 镜像没有 `USER` 指令（即 root），所以能读。哪天上游改成非 root 用户，这条自动发现会失效，届时改为在后台手工填 Access Token。

## NapCat

QQ 协议端。**可选组件**：不用 QQ 就不用起，跟沙箱功能完全无关。

### 方向先搞清

AstrBot 的 `aiocqhttp` 适配器是**服务端**（`ws_reverse_host` / `ws_reverse_port`，默认 `0.0.0.0:6199`），NapCat 是**客户端**，主动连过来。所以：

- 反向 WS 地址是 `ws://astrbot:6199/ws`，靠 `ans-network` 的主机名解析；
- AstrBot 的 6199 **不需要**映射到宿主机，NapCat 也不需要开放 3000/3001；
- 只有 NapCat 的 WebUI（6099）需要宿主端口，默认绑回环。

### 首次启动会生成什么

`MODE=astrbot` 是镜像内置的模板，等价于下面这段配置（`templates/templates/astrbot.json`）：

```json
{ "network": { "websocketClients": [ {
  "enable": true, "name": "rws", "url": "ws://astrbot:6199/ws",
  "messagePostFormat": "array", "token": "", "heartInterval": 30000, "reconnectInterval": 30000
} ] } }
```

它只在 `data/config/onebot11.json` **不存在**时被写入。之后改 `MODE` 不会有任何效果——要改就走 WebUI 的「网络配置」，改动会落到 `data/config/` 里并持久化。

同理，`WEBUI_TOKEN` 只在 `data/config/webui.json` 缺失时用来初始化，之后就归 `webui.json` 管。**改了 `.env` 里的 token 但 WebUI 还是旧口令，就是这个原因**，删 `data/config/webui.json` 重启才会重新初始化。

### 登录

两种方式，都要扫码：

1. **日志二维码**：`docker compose logs -f napcat`，往上翻到二维码，手机 QQ 扫；
2. **WebUI 快速登录**：`ssh -L 6099:127.0.0.1:6099 <宿主>` 然后浏览器开 `http://127.0.0.1:6099/webui`，输入 `WEBUI_TOKEN`，在那里选账号并扫码。

登录态存在 `data/qq/`（容器内 `/app/.config/QQ`）。**这个目录删了就要重新扫码**，换镜像、重建容器都不会掉线。

### 让它跑得稳的几个设置

- **`ACCOUNT`**：填上 QQ 号会以 `-q <号>` 启动，跳过 WebUI 里的账号选择。仍然需要扫码或快速登录，不是免登录。
- **`NAPCAT_UID` / `NAPCAT_GID`**：默认 `0`（root）。改成非 0 时，`data/` 下三个目录必须允许该 UID 读写，否则 QQ 写不了登录态，表现是扫完码又掉回登录页。
- **`shm_size: 256m`**：QQ 是 Electron 应用，默认 64MB 的 `/dev/shm` 在部分内核上会让渲染进程崩，日志里能看到莫名其妙的退出。这个值我按常见 Electron 需求给的，不是官方要求。

### 排错顺序

```bash
# 1. NapCat 是否连上了 AstrBot（日志里应看到反向 WS 已连接 / 收到心跳）
docker compose logs napcat | tail -40

# 2. 容器内能否解析并连通 astrbot:6199
docker exec napcat getent hosts astrbot
docker exec napcat bash -c 'exec 3<>/dev/tcp/astrbot/6199 && echo tcp-ok'

# 3. AstrBot 侧是否收到连接（日志里 aiocqhttp 相关行）
docker logs astrbot | grep -i -E "aiocqhttp|websocket" | tail -20
```

连不上最常见的原因是 AstrBot 后台没启用 QQ 平台、或者启用了但端口不是 6199（改过就要在 `onebot11.json` 里同步改 URL）。

