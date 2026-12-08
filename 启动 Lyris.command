#!/usr/bin/env bash
# 双击运行：编译最新代码、安装到「应用程序」并打开 Lyris。
cd "$(dirname "$0")" || exit 1
./scripts/build-app.sh --install
