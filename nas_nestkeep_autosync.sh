#!/bin/bash
#
# NestKeep 原生 App 自动跟版脚本（NAS 上运行）
#
# 原理：每 2 分钟（crontab）查询 Docker Hub 上 hhxxc/nestkeep-release:latest
# 的 manifest digest，与本地基线对比；有变化就 docker pull 该镜像并解包出
# IPA 与更新清单（latest-<flavor>.json）到 data/nestkeep 发布目录。
#
# 为什么走 Docker Hub 而不是 GitHub Releases：NAS 家宽直连 github.com /
# release-assets 被墙（实测 ~11s 失败），镜像站也不稳；而 Docker Hub 拉取
# 链路已被 ezbk_autodeploy.sh 长期验证可用。CI（build-native-ios.yml 的
# publish-release-image job）每次发语义版本 Release 都会重推该镜像 → digest 变化。
#
# 特性：
#   - 零凭据：只读 Docker Hub 公开 API + docker pull 公开镜像
#   - 首次运行只记录基线，不解包
#   - 网络查询失败静默跳过，下轮重试；解包失败不更新基线，下轮自动重试
#   - 版本递增保护：镜像站可能返回旧缓存，候选清单版本不高于已发布版本时跳过发布，
#     避免把 App 更新清单/安装包降级
#   - 与手动发版脚本 nas_publish_nestkeep.py 不冲突：同目录、按文件覆盖
#
# 手动检查：bash /volume2/docker/ezbk/nestkeep_autosync.sh && tail nk_autosync.log
#
set -u

# 个人覆盖：同目录 nas.local.sh（已 gitignore）可定义 RELEASE_IMAGE / NK_DATA_DIR 等
LOCAL_OVERRIDE="$(cd "$(dirname "$0")" && pwd)/nas.local.sh"
[ -f "$LOCAL_OVERRIDE" ] && . "$LOCAL_OVERRIDE"

RELEASE_IMAGE="${RELEASE_IMAGE:-hhxxc/nestkeep-release}"
DATA_DIR="${NK_DATA_DIR:-/volume2/docker/ezbk/nestkeep}"
STATE_DIR="${NK_STATE_DIR:-/volume2/docker/ezbk}"
DIGEST_FILE="$STATE_DIR/.nk_autosync_last_digest"
LOG="$STATE_DIR/nk_autosync.log"
LOCK="$STATE_DIR/.nk_autosync.lock"

# 告警：走 NAS 本机 Apprise API（渠道配置在容器 data 里，脚本零凭据）。
# 仅在「连续失败达阈值」与「恢复」时发送，通知本身失败静默（不影响主流程）。
APPRISE_URL="${NK_APPRISE_URL:-http://localhost:8082/notify/8b}"
FAIL_FILE="$STATE_DIR/.nk_autosync_failcount"

# docker 路径：群晖 cron 环境下 PATH 不含 /usr/local/bin，逐个探测
DOCKER_BIN="docker"
command -v docker >/dev/null 2>&1 || DOCKER_BIN="/usr/local/bin/docker"

ts() { date +"%Y-%m-%d %H:%M:%S"; }
log() { echo "[$(ts)] $1" >> "$LOG"; }

# $1=标题 $2=正文 $3=类型(warning|info)；payload 用临时文件避开 SSH/JSON 转义坑
notify() {
    [ -n "$APPRISE_URL" ] || return 0
    local tmp
    tmp=$(mktemp)
    printf '{"title":"%s","body":"%s","type":"%s","format":"text"}' "$1" "$2" "${3:-warning}" > "$tmp"
    curl -s -m 30 -X POST "$APPRISE_URL" -H "Content-Type: application/json" -d @"$tmp" >/dev/null 2>&1
    rm -f "$tmp"
}

# 连续失败计数：第 3 次与之后每满 30 次发一次告警，恢复时发通知
mark_fail() { # $1=固定措辞的失败原因（不含引号/反斜杠，保证 JSON 安全）
    local count=0
    [ -f "$FAIL_FILE" ] && count=$(cat "$FAIL_FILE" 2>/dev/null)
    case "$count" in ''|*[!0-9]*) count=0 ;; esac
    count=$((count + 1))
    echo "$count" > "$FAIL_FILE"
    if [ "$count" -eq 3 ] || [ $((count % 30)) -eq 0 ]; then
        notify "巢记自动跟版失败" "NestKeep 发版同步已连续失败 $count 次（每 2 分钟自动重试）。原因：$1"
        log "WARN: 已发送告警（连续失败 $count 次）"
    fi
}

mark_ok() {
    if [ -f "$FAIL_FILE" ]; then
        local count
        count=$(cat "$FAIL_FILE" 2>/dev/null)
        rm -f "$FAIL_FILE"
        case "$count" in ''|*[!0-9]*) count=0 ;; esac
        if [ "$count" -ge 3 ]; then
            notify "巢记自动跟版恢复" "此前连续失败 $count 次，现已恢复正常。" info
            log "已发送恢复通知（此前失败 $count 次）"
        fi
    fi
}

if ! mkdir "$LOCK" 2>/dev/null; then
    # 锁目录残留（断电/被杀）超过 30 分钟视为陈旧，清掉重试
    if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
        log "WARN: 清理陈旧锁（>30 分钟，疑似上次异常退出残留）"
        rm -rf "$LOCK"
        if ! mkdir "$LOCK" 2>/dev/null; then
            log "ERROR: 陈旧锁清理后仍无法获取锁"
            exit 1
        fi
    else
        log "已有实例在运行，跳过"
        exit 0
    fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

# 1. 先把镜像取到本地（未更新时只走 manifest，秒级返回），再用本地镜像 ID 判断版本。
#    原实现查 hub.docker.com 的 API，NAS 在墙内长期超时（同 autodeploy 的教训：
#    静默失败很久都没人发现），改为完全依赖能连通的镜像站。
PULL_MIRRORS="${NK_PULL_MIRRORS:-docker.1ms.run docker.m.daocloud.io dockerpull.org docker.1panel.live}"

do_pull() {
    if "$DOCKER_BIN" pull -q "$RELEASE_IMAGE:latest" >> "$LOG" 2>&1; then
        return 0
    fi
    log "WARN: 直连拉取失败，尝试镜像站"
    for mirror in $PULL_MIRRORS; do
        if "$DOCKER_BIN" pull -q "$mirror/$RELEASE_IMAGE:latest" >> "$LOG" 2>&1; then
            "$DOCKER_BIN" tag "$mirror/$RELEASE_IMAGE:latest" "$RELEASE_IMAGE:latest" >> "$LOG" 2>&1
            "$DOCKER_BIN" rmi "$mirror/$RELEASE_IMAGE:latest" >/dev/null 2>&1
            log "从镜像站 $mirror 拉取成功"
            return 0
        fi
    done
    return 1
}

if ! do_pull; then
    log "WARN: 所有源拉取失败，跳过本次"
    mark_fail "镜像拉取失败（直连与全部镜像站均不可达）"
    exit 0
fi

REMOTE=$("$DOCKER_BIN" inspect --format '{{.Id}}' "$RELEASE_IMAGE:latest" 2>/dev/null)
if [ -z "$REMOTE" ]; then
    log "WARN: 读取本地镜像 ID 失败，跳过本次"
    mark_fail "读取本地镜像 ID 失败"
    exit 0
fi

LAST=""
[ -f "$DIGEST_FILE" ] && LAST=$(cat "$DIGEST_FILE")

# 无更新：静默退出（有历史失败则顺手清零/发恢复通知——无待同步任务即视为健康）
if [ "$REMOTE" = "$LAST" ]; then
    mark_ok
    exit 0
fi

# 首次运行：只记基线，不解包
if [ -z "$LAST" ]; then
    echo "$REMOTE" > "$DIGEST_FILE"
    log "初始化镜像 ID 基线：$REMOTE"
    mark_ok
    exit 0
fi

# 2. 有新镜像：解包（镜像已在上一步拉好）
log "发现新发版镜像：$REMOTE（旧：$LAST），开始同步"

# scratch 镜像无 CMD，create 需显式 entrypoint（仅创建容器不执行，任何值都可）
CID=$("$DOCKER_BIN" create --entrypoint /bin/true "$RELEASE_IMAGE:latest" 2>> "$LOG")
if [ -z "$CID" ]; then
    log "ERROR: docker create 失败，基线未更新，下轮重试"
    mark_fail "docker create 失败"
    exit 1
fi

# 从清单 ipaUrl 提取文件名（容忍带/不带空格、URL 查询串）。
# ⚠️ glob 用 latest*.json（含无横杠的 latest.json，dev 主清单），
# latest-*.json 会漏掉它。
# $1=清单所在目录（缺省 $DATA_DIR）
manifest_ipa_names() {
    grep -h -o '"ipaUrl": *"[^"]*"' "${1:-$DATA_DIR}"/latest*.json 2>/dev/null \
        | sed 's/.*\/\([^\/"?]*\)"/\1/' | sort -u
}

# 3. 先解包到暂存目录并校验「镜像自身内容」，通过才发布到正式目录：
#    - 防镜像/解包异常污染发布目录（校验失败时正式目录原样未动）
#    - 不受发布目录里历史遗留清单影响（2026-10-20 教训：目录里旧的
#      latest-pro.json 引用的 IPA 已被历史清理删掉，若按目录校验会
#      卡住与本次镜像无关的同步；另曾混入非 IPA 内容的 .ipa 后缀文件
#      manifest-trilium.ipa，按 mtime 取最新 .ipa 校验也会死循环）
STAGING="$STATE_DIR/.nk_staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"
"$DOCKER_BIN" cp "$CID":/data/. "$STAGING/" >> "$LOG" 2>&1
"$DOCKER_BIN" rm "$CID" >/dev/null 2>&1

if ! ls "$STAGING"/latest*.json >/dev/null 2>&1; then
    log "ERROR: 镜像内无 latest*.json 清单，基线未更新，下轮重试"
    mark_fail "镜像内无更新清单"
    rm -rf "$STAGING"
    exit 1
fi

CHECK_OK=1
while IFS= read -r ipa_name; do
    [ -n "$ipa_name" ] || continue
    ipa_file="$STAGING/$ipa_name"
    if [ ! -f "$ipa_file" ]; then
        log "ERROR: 镜像清单引用的 $ipa_name 不在镜像内，基线未更新，下轮重试"
        CHECK_OK=0
        break
    fi
    if ! head -c 2 "$ipa_file" | grep -q "PK"; then
        log "ERROR: 镜像清单引用的 $ipa_name 文件头非 PK，基线未更新，下轮重试"
        CHECK_OK=0
        break
    fi
done <<< "$(manifest_ipa_names "$STAGING")"
if [ "$CHECK_OK" -ne 1 ]; then
    mark_fail "镜像清单引用的 IPA 缺失或损坏"
    rm -rf "$STAGING"
    exit 1
fi

# 3.5 版本递增保护：镜像站可能返回旧缓存（2026-12-06 实测某镜像站曾长时间滞后），
#     若把旧镜像当成新版本发布，会把 App 更新清单和安装包降级（手机端表现为
#     「版本倒退」或更新反复消失）。这里逐清单按**同名文件**比较版本：
#       - 候选 > 已发布 / 首次发布 → 允许发布
#       - 候选 == 已发布         → 同一版本（重复拉取），跳过
#       - 候选 <  已发布         → 跳过，防止降级
#     dev 与 stable 的版本号各自独立推进，必须按同名清单比较，不能跨变体取最大。
manifest_version() {
    grep -o '"version"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/'
}

# 语义版本比较：$1 > $2 返回 0；否则返回 1；任一不是三段纯数字返回 2
semver_gt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, "."); nb = split(b, y, ".")
        if (na != 3 || nb != 3) exit 2
        for (i = 1; i <= 3; i++) {
            if (x[i] !~ /^[0-9]+$/ || y[i] !~ /^[0-9]+$/) exit 2
            if (x[i] + 0 > y[i] + 0) exit 0
            if (x[i] + 0 < y[i] + 0) exit 1
        }
        exit 1
    }'
}

HAS_NEWER=0
HAS_OLDER=0
while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    base=$(basename "$manifest")
    new_version=$(manifest_version "$manifest")
    if [ -z "$new_version" ]; then
        log "ERROR: $base 缺少 version 字段，基线未更新，下轮重试"
        mark_fail "候选清单缺少版本号"
        rm -rf "$STAGING"
        exit 1
    fi

    current_file="$DATA_DIR/$base"
    current_version=""
    [ -f "$current_file" ] && current_version=$(manifest_version "$current_file")

    if [ -z "$current_version" ]; then
        log "版本检查：$base 首次发布 $new_version"
        HAS_NEWER=1
        continue
    fi

    semver_gt "$new_version" "$current_version"
    case $? in
        0)
            log "版本检查：$base 候选 $new_version > 已发布 $current_version"
            HAS_NEWER=1
            ;;
        2)
            log "WARN: $base 版本号格式异常（候选 $new_version / 已发布 $current_version），按不递增处理"
            HAS_OLDER=1
            ;;
        *)
            if [ "$new_version" = "$current_version" ]; then
                log "版本检查：$base 候选与已发布同为 $new_version，跳过"
            else
                log "WARN: $base 候选 $new_version 低于已发布 $current_version，跳过（防镜像站旧缓存降级）"
                HAS_OLDER=1
            fi
            ;;
    esac
done <<< "$(ls "$STAGING"/latest*.json 2>/dev/null)"

if [ "$HAS_NEWER" -ne 1 ]; then
    log "未发布：候选清单没有更高版本（当前镜像可能是镜像站旧缓存），基线更新为 $REMOTE"
    rm -rf "$STAGING"
    echo "$REMOTE" > "$DIGEST_FILE"
    mark_ok
    exit 0
fi

if [ "$HAS_OLDER" -eq 1 ]; then
    # 同一镜像里出现「有的比已发布新、有的旧」：源数据不一致，宁可等下轮也不混着发
    log "WARN: 候选清单同时存在低版本与高版本，跳过发布（基线未更新，下轮重试）"
    rm -rf "$STAGING"
    exit 1
fi

# 4. 发布：暂存内容覆盖进正式目录
#    ⚠️ 必须 -r（群晖 cp 对 "$SRC"/. 目录源无 -r 会拒绝复制整个目录）；
#    cp 失败必须拦截——否则基线被消费但内容没发布，该版本就永远丢了
mkdir -p "$DATA_DIR"
if ! cp -rf "$STAGING"/. "$DATA_DIR"/ >> "$LOG" 2>&1; then
    log "ERROR: 发布复制失败，基线未更新，下轮重试"
    mark_fail "发布复制失败"
    rm -rf "$STAGING"
    exit 1
fi
rm -rf "$STAGING"
# docker cp 以 root 执行后文件属主变 root，会挡住以后 hhxxc 手动发版脚本的覆盖写；
# 只归还第一层文件（清单/IPA），不动 proxy-cache 子目录——容器（uid 1000）对它有写权限
DATA_OWNER=$(stat -c '%U:%G' "$DATA_DIR" 2>/dev/null)
if [ -n "$DATA_OWNER" ]; then
    find "$DATA_DIR" -maxdepth 1 ! -name "$(basename "$DATA_DIR")" -exec chown "$DATA_OWNER" {} + 2>/dev/null
fi

# 5. 历史遗留体检（仅告警不拦截）：发布目录中清单引用的 IPA 若缺失，
#    对应变体 App 更新将走反代/GitHub 兜底，下次该变体发版会自愈
while IFS= read -r ipa_name; do
    [ -n "$ipa_name" ] || continue
    [ -f "$DATA_DIR/$ipa_name" ] || \
        log "WARN: 发布目录清单引用的 $ipa_name 缺失（历史遗留，App 走兜底下载）"
done <<< "$(manifest_ipa_names "$DATA_DIR")"

# 6. 清理旧 IPA：未被清单引用的按修改时间只保留最近 5 个（每个 ~2-5MB）；
#    清单引用的永不删（否则 App 更新直链 404，只能走反代兜底）
ls -t "$DATA_DIR"/*.ipa 2>/dev/null | while IFS= read -r f; do
    base=$(basename "$f")
    case "
$(manifest_ipa_names "$DATA_DIR")" in *"
$base"*) continue ;; esac
    KEEP=$(( ${KEEP:-0} + 1 ))
    [ "$KEEP" -le 5 ] && continue
    rm -f "$f"
done

mark_ok
echo "$REMOTE" > "$DIGEST_FILE"
VERSIONS=$(grep -h -o '"version": *"[^"]*"' "$DATA_DIR"/latest*.json 2>/dev/null | tr '\n' ' ')
log "同步完成，已更新基线。当前清单版本：$VERSIONS"

# 日志只留最近 500 行
tail -n 500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
