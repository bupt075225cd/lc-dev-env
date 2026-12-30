# ===== 开发环境基础镜像（构建源参数化）=====
# 默认使用公共源，适用于 GitHub Actions CI 构建；
# 本机构建时由 build.sh 传入内网 SWR / 阿里云镜像参数。

ARG BASE_IMAGE=docker.io/library/ubuntu:latest
ARG GO_VERSION=1.27.4
ARG NODE_VERSION=26.13.1
ARG GO_DL_BASE=https://go.dev/dl
ARG NODE_DL_BASE=https://nodejs.org/dist
# DeepSeek Harness 版本：默认 npm latest；可传 --build-arg DSH_VERSION=0.2.2-rc.5 固定
ARG DSH_VERSION=latest
# npm 源：默认官方源（CI）；本机可用 --build-arg NPM_REGISTRY=https://registry.npmmirror.com
ARG NPM_REGISTRY=https://registry.npmjs.org

FROM ${BASE_IMAGE}

# FROM 之后需重新声明要在 RUN 中使用的 ARG
ARG GO_VERSION
ARG NODE_VERSION
ARG GO_DL_BASE
ARG NODE_DL_BASE
ARG DSH_VERSION
ARG NPM_REGISTRY

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Asia/Shanghai \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
    GOPROXY=https://goproxy.cn,direct

# 1) apt 保持默认源，安装基础工具链
#    g++ -> 系统 GCC 15.2；python3 -> 系统 3.14.4；git -> 系统 2.53
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential gcc g++ make cmake pkg-config \
        python3 python3-pip python3-venv python3-dev \
        git curl wget ca-certificates xz-utils \
        vim less bash-completion \
        libssl-dev zlib1g-dev libffi-dev libbz2-dev \
        libreadline-dev libsqlite3-dev libncurses-dev \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# 2) Go 官方二进制（下载源由 GO_DL_BASE 决定）
RUN set -eux; \
    dpkg --print-architecture | grep -q amd64 && GO_ARCH=amd64 || GO_ARCH=arm64; \
    curl -fsSL "${GO_DL_BASE}/go${GO_VERSION}.linux-${GO_ARCH}.tar.gz" -o /tmp/go.tar.gz; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm -f /tmp/go.tar.gz

# 3) Node.js 官方二进制（下载源由 NODE_DL_BASE 决定）
RUN set -eux; \
    dpkg --print-architecture | grep -q amd64 && NODE_ARCH=x64 || NODE_ARCH=arm64; \
    curl -fsSL "${NODE_DL_BASE}/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" -o /tmp/node.tar.xz; \
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1; \
    rm -f /tmp/node.tar.xz

# 3.5) pnpm 包管理器（通过 npm 全局安装）
RUN npm install -g --registry="${NPM_REGISTRY}" pnpm

# 3.6) DeepSeek Harness CLI（npm 全局安装，dsh 位于 /usr/local/bin）
RUN npm install -g --registry="${NPM_REGISTRY}" "@deepseek-ai/dsh@${DSH_VERSION}" \
    && dsh --version

# 4) Git 用户身份与分页器配置（固化进镜像）
#    core.pager=less：git log/diff 等长输出可上下翻页，避免只显示 --More--
#    core.quotepath=false：git status/diff 直接显示中文等非 ASCII 路径，不转义为八进制
RUN git config --global user.email "nonpvirvatemail@163.com" \
    && git config --global user.name "Liu Cong" \
    && git config --global core.pager less \
    && git config --global core.quotepath false

# 5) 安装 SSH 服务，允许 root 密码登录（密码 123456）
#    root 密码登录默认被限制，通过 sshd_config.d 覆盖为允许密码登录。
#    sshd 不会继承镜像的 ENV，因此用 SetEnv 把 PATH / GOPROXY / 时区 / locale
#    注入 SSH 会话，否则 ssh 登录后 go、node、pnpm 都不在 PATH 里。
#    注意：sshd 只生效第一条 SetEnv 指令（同名指令后面的会被忽略），
#    所以多个变量必须写在同一条 SetEnv 里。
RUN apt-get update && apt-get install -y --no-install-recommends openssh-server tzdata \
    && echo 'root:123456' | chpasswd \
    && mkdir -p /run/sshd /etc/ssh/sshd_config.d \
    && printf '%s\n' \
          'PermitRootLogin yes' \
          'PasswordAuthentication yes' \
          'SetEnv PATH=/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin GOPROXY=https://goproxy.cn,direct TZ=Asia/Shanghai LANG=C.UTF-8 LC_ALL=C.UTF-8' \
          > /etc/ssh/sshd_config.d/00-dev-env.conf \
    && printf '%s\n' \
          'export PATH="/usr/local/go/bin:$PATH"' \
          'export GOPROXY="https://goproxy.cn,direct"' \
          > /etc/profile.d/dev-env.sh \
    && chmod 644 /etc/profile.d/dev-env.sh \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

EXPOSE 22 3080

# 6) bash 交互增强：git Tab 补全 + 分支提示符
#    - 内置官方 git-completion.bash：git 的子命令/分支/文件补全（Git 自动补全的实际实现）
#    - 内置官方 git-prompt.sh：提供 __git_ps1，在提示符中显示当前分支
#    - source bash-completion：提供 git 之外其他命令的补全（apt/systemctl 等）
#    注意：ssh 登录的交互 shell 只读 ~/.bashrc，所以必须写进 .bashrc
#    （/etc/profile.d/bash_completion.sh 仅对 login shell 生效，嵌套 bash 里会失效）。
COPY files/git-completion.bash /root/git-completion.bash
COPY files/git-prompt.sh /root/git-prompt.sh
RUN printf '%s\n' \
        'if [ -f /usr/share/bash-completion/bash_completion ]; then' \
        '    . /usr/share/bash-completion/bash_completion' \
        'fi' \
        'source ~/git-completion.bash' \
        'source ~/git-prompt.sh' \
        'export PS1='"'"'[\u@\h \W\[\033[32m\]$(__git_ps1 " (%s)")\[\033[0m\]]\$ '"'"'' \
        >> /root/.bashrc

# 7) 入口脚本：启动 sshd，并在前台守护 dsh web（自动重启）
COPY files/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 755 /usr/local/bin/entrypoint.sh

# 8) root 运行，工作目录为挂载点
WORKDIR /home/data
CMD ["/usr/local/bin/entrypoint.sh"]
