#!/usr/bin/env bash
mkdir -p /opt/cka-mock
# give the asset upload a moment, then prepare the exam
for _ in $(seq 1 60); do [ -s /opt/cka-mock/setup.sh ] && [ -s /opt/cka-mock/checks.sh ] && [ -s /opt/cka-mock/exam ] && break; sleep 1; done
bash /opt/cka-mock/setup.sh >/var/log/cka-mock-setup.log 2>&1
