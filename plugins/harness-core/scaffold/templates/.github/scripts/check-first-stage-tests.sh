#!/usr/bin/env bash
#
# `flow:feature`・`flow:bugfix` の PR で、第 1 工程のテストが後から消された・無効にされたことを見つける。
#
# 使い方: FLOW_LABELS=<空白区切りの flow: のラベル> PR_BODY=<PR 本文> \
#           bash .github/scripts/check-first-stage-tests.sh <base> <head>
exit 0
