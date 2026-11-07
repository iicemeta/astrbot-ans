# docker-composes

按「一个服务一个 compose 项目」拆分部署，互不干扰；只共享一张外部网络 `ans-network`，容器间用主机名直连。

```
docker-composes/
├── astrbot/
│   ├── docker-compose.yml    # 机器人主体 + WebUI
│   └── data/                 # 首次启动后生成（挂到容器 /AstrBot/data）
├── shipyard-neo/
│   ├── docker-compose.yml    # Bay（控制面）+ Gull（共用 Chromium）
│   ├── config.yaml           # Bay 运行配置
│   ├── bay-data/             # bay.db + credentials.json，必须留
│   └── bay-cargos/           # 沙箱 /workspace 落盘位置，必须留
└── napcat/                   # 预留，暂不写
```

## 放到目标机器

这套文件本身不含任何本机信息：**所有绑定路径都相对 compose 文件所在目录**，没有绝对路径、没有用户名、不假设宿主是 Linux 还是 Windows（也没挂 `/etc/localtime` 这类平台相关文件）。把 `docker-composes/` 整个目录原样拷到任意一台有 Docker 的机器上，进入对应子目录 `docker compose up -d` 即可。

唯一的结构要求：`astrbot/` 与 `shipyard-neo/` 保持同级——AstrBot 要只读挂载 `../shipyard-neo/bay-data` 去读凭证。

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
| `TZ` | `Asia/Shanghai` | 两个容器的时区；shell 里已 `export TZ` 则自动跟随 |
| `ASTRBOT_PORT` | `6185` | WebUI 映射到宿主机的端口（端口冲突时改） |
| `BAY_BIND` | `127.0.0.1` | Bay 8114 绑定的宿主地址，改成 `0.0.0.0` 才允许外部访问 |
| `DOCKER_SOCK` | `/var/run/docker.sock` | Bay 用的 Docker socket 路径（rootless 环境不是这个） |

`cargo.host_root_path` 故意没做成变量：它属于 Bay 的应用配置，且**默认应保持 `null`**（自动探测），理由见「已知边界」第 4 条。

## 为什么不用一个 compose

单个 compose 里把 AstrBot 和 Bay 混在一起，`docker compose pull` 会把两边一起升级，而且一旦要单独重建 Bay 就得带上 AstrBot。分开之后：

- 每边独立 `pull && up -d`，升级互不影响；
- 全程只用官方镜像，不 build、不改上游代码，自动更新链路完整；
- 跨项目通信靠外部网络，不靠 `depends_on`（跨 compose 项目本来也不支持）。

## 启动

### 0. 一次性建网络

```bash
docker network inspect ans-network >/dev/null 2>&1 || docker network create ans-network
```

### 1. 先起沙箱侧

```bash
cd docker-composes/shipyard-neo
mkdir -p bay-data bay-cargos        # 预先建成当前用户所有，避免由 Docker 以 root 创建
docker compose up -d              # 只起 bay
docker compose --profile browser up -d   # 需要浏览器能力时再带上 gull
docker compose logs -f bay
```

首启会做三件事：建库 `bay-data/bay.db`、生成 API Key 写进 `bay-data/credentials.json`、初始化 `bay-cargos/`。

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
| Profile | `python-default` |
| TTL | `0`（见下面「已知边界」第 1 条，建议关掉 TTL 交给空闲回收） |

Endpoint 必须写容器名 `bay`，不能写 `127.0.0.1:8114`——AstrBot 是从自己容器里发起请求的，回环地址指向它自己。

保存后不应该出现红色告警。若提示找不到凭证，先确认 `shipyard-neo/bay-data/credentials.json` 存在。

## 端口与访问

| 端口 | 绑定位置 | 用途 | 怎么访问 |
|---|---|---|---|
| 6185 | `0.0.0.0`（可用 `ASTRBOT_PORT` 改宿主机端口） | AstrBot WebUI | `http://<宿主IP>:6185`，需安全组/防火墙放行；建议前面挂反代 + HTTPS |
| 8114 | `127.0.0.1`（可用 `BAY_BIND` 改） | Bay API，仅供调试 | `ssh -L 8114:127.0.0.1:8114 <宿主>`，或 `docker exec bay curl ...` |
| 6199 | 未映射 | OneBot v11 WS | NapCat 走 `astrbot:6199`，不需要宿主机端口 |
| 沙箱端口 | 不映射 | Ship / Gull | 只在 `ans-network` 内部互通 |

8114 只绑回环是刻意的：Bay 的 API Key 就是唯一鉴权，没必要暴露到公网。AstrBot 用 `http://bay:8114` 走容器网络，跟这个映射无关。

**6185 是这套部署唯一对公网开放的端口，先改密码再放行。** AstrBot 内置默认账号 `astrbot` / `astrbot`（`astrbot/core/utils/auth_password.py:16`），初始口令没改就等于把机器人后台交给全网。建议顺序：先 `ssh -L 6185:127.0.0.1:6185` 进后台改掉强口令，再开安全组；有条件直接前置反代 + HTTPS + 访问控制。

## 验证

以下命令都在 Docker 守护进程所在的主机上执行。通过 `DOCKER_HOST` 远程操作时 `docker exec` / `docker inspect` 一样可用，但**不要**用 `curl http://127.0.0.1:8114` —— 那查的是发起命令那台机器自己的回环。

```bash
# Bay 存活（容器内自检，不依赖端口映射）
docker exec bay curl -sf http://localhost:8114/health

# 三个容器在同一张网里
docker network inspect ans-network --format '{{range .Containers}}{{.Name}} {{end}}'

# 反向连通性：Bay 容器内能否解析并访问 astrbot
docker exec bay curl -sf -o /dev/null -w '%{http_code}\n' http://astrbot:6185

# Bay 是否拿到 docker socket（拿不到就建不了沙箱）
docker exec bay ls -l /var/run/docker.sock
```

然后在 WebUI 里对机器人说一句「用 shell 执行 `pwd && ls -la`」。成功时容器列表里会多出一个 `ship-xxxx`，`bay-cargos/` 下会多一个目录。

## 升级

```bash
docker compose pull && docker compose up -d   # 各自目录里执行
```

镜像缓存在守护进程所在主机上，跟你在哪台机器敲命令无关。Bay 的 `image_pull_policy` 设成了 `if_not_present`，建沙箱不会每次去拉 Ship 镜像；想让沙箱镜像也跟着升级，额外执行一次：

```bash
docker pull ghcr.io/astrbotdevs/shipyard-neo-ship:latest
docker pull ghcr.io/astrbotdevs/shipyard-neo-gull:latest
```

已在运行的沙箱用的是旧镜像，要换新镜像得让沙箱重建（TTL 到期或手动删）。

## pip 镜像源

`config.yaml` 里**没有**专门的 pip 源字段，Bay 的 profile 只提供 `env` 一个注入点。但 `env` 不能直接写 URL，原因是一处拼接/拆分的实现细节：

- Bay 用 `:` 把 `profile.env` 拼成 `BAY_PROFILE_ENV`（`pkgs/bay/app/drivers/docker/docker.py:303`）；
- Ship 的 `entrypoint.sh:14` 再按 `:` 拆开写进 `/workspace/.bay_env.sh`，于是 `PIP_INDEX_URL=https://pypi.tuna...` 被切成 `export PIP_INDEX_URL=https`；
- 这个 `.bay_env.sh` 在每条 shell / python 执行前都会被 source（`pkgs/ship/app/components/user_manager.py:147-151`、`ipython.py:61`），它会**盖掉**容器里正确的值，pip 反而不能用。

所以改用「指向配置文件的路径变量」，三个 profile 里都已经写好：

```yaml
PIP_CONFIG_FILE: "/workspace/.pip/pip.conf"
```

值是路径、不含冒号，能安全穿过上面那层拼接。剩下的只需在沙箱里建一次文件（用 AstrBot 的 shell 工具执行）：

```bash
mkdir -p /workspace/.pip && printf '[global]\nindex-url = https://pypi.tuna.tsinghua.edu.cn/simple\n' > /workspace/.pip/pip.conf
```

验证：

```bash
pip config list     # 期望看到 global.index-url='https://pypi.tuna.tsinghua.edu.cn/simple'
```

三点说明：

- 文件在 `/workspace` 里，寿命等于你的工作区：session 空闲回收、容器重启都还在，只有沙箱重建（TTL 到期 / AstrBot 重启 / 探活失败）才需要重做；
- `PIP_CONFIG_FILE` 指向不存在的文件时 pip 会静默跳过并回退默认源（`pip/_internal/configuration.py:295`），所以没建之前也不会把 pip 弄坏；
- 若目标机出口 IP 访问 TUNA 返回 403（TUNA 有按源 IP 拦截的先例），把 `index-url` 换成 `https://mirrors.aliyun.com/pypi/simple/`。apt 源不在这层可配——`sources.list` 是构建时烘焙进镜像的，profile 没有挂载能力，运行时改了也不持久。

## 已知边界（不是配置能解决的）

1. **TTL 到期会连工作区一起删。** AstrBot 侧没有续期逻辑，`shipyard_neo_ttl` 到点后 Bay 的 GC 会销毁 sandbox 并级联删除托管 cargo，`/workspace` 变空。所以后台里把 TTL 设成 `0`（Bay 语义为「不因 TTL 过期」），靠 profile 的 `idle_timeout: 1800` 回收算力——空闲回收只销毁 session，不动 cargo。
2. **重建沙箱等于换新工作区。** AstrBot 的 `create_sandbox` 只传 profile 和 ttl，不带 `cargo_id`，Bay 就会建托管 cargo，删沙箱时级联删掉。重建发生在探活失败、AstrBot 重启、TTL 过期这几种情况。想跨重启保留数据，需要 AstrBot 支持外部 cargo，属于上游改动。
3. **`bay-data` / `bay-cargos` 必须留在宿主机磁盘。** 这两个目录被删 = 元数据 + 凭证 + 全部工作区一起没。别把它们放 tmpfs 或容器可写层。
4. **cargo 目录要靠宿主机路径 bind 进沙箱。** Bay 自己只看到容器内路径 `/var/lib/bay/cargos`，但它要交给 Docker 的是**宿主机**上的绝对路径。标准 Linux 宿主机上 Bay 会读 `/proc/self/mountinfo` 自动探测，所以 `host_root_path: null` 在任何机器上都成立。只有 rootless Docker、DinD（里面再套一层）、或路径经过额外映射时探测才会失准，症状是**沙箱里 `/workspace` 为空且不报错**。这种情况下填写的值因部署位置而异，先查再填：

   ```bash
   docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/bay/cargos"}}{{.Source}}{{end}}{{end}}' bay
   ```

   把输出（宿主机上那个 `bay-cargos` 的绝对路径）写进 `config.yaml` 的 `cargo.host_root_path`，然后 `docker compose restart bay`。
5. **Bay 持有 docker.sock（读写）。** 这是它创建沙箱容器的必要权限，等价于宿主机 root。这张网里别放不可信的容器。
6. **凭证自动发现依赖 AstrBot 以 root 运行。** `credentials.json` 由 Bay 写成 `0600`、属主 root；当前 `soulter/astrbot` 镜像没有 `USER` 指令（即 root），所以能读。哪天上游改成非 root 用户，这条自动发现会失效，届时改为在后台手工填 Access Token。

## NapCat（后续）

预留目录 `napcat/`。写的时候只需要：

- 同样声明 `networks: ans-network: external: true`；
- 反向 WS 地址填 `ws://astrbot:6199/ws`（主机名直连，AstrBot 的 6199 不必映射到宿主机）；
- 自己的配置目录挂到 `/app/napcat/config`，并持久化 QQ 登录态。

AstrBot 那边的 `6199` 端口映射在 `astrbot/docker-compose.yml` 里已经注释保留，需要外部客户端时才放开。
