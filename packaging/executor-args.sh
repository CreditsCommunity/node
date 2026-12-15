#!/bin/sh
# Prints the java @argfile that starts the contract executor as a Java module with a fixed set of
# JVM options, for the JDK it runs on.
#
# Usage: executor-args.sh <jdk home> [jar dir] > contract-executor.args
#   jdk home: the JDK the executor runs on; its modules are read from <jdk home>/release, so the
#             file can be made for another system's JDK (the Windows and macOS packages)
#   jar dir:  the folder of contract-executor-core.jar and contract-executor.jar as the executor's
#             working directory sees it; empty (the default) for the node's folder
#
# Executor releases that ship contract-executor-core.jar (the executor's own module) start only with
# these options: the core jar on the module path, the jar with the libraries on the class path, and
# --limit-modules naming every module of the JDK except jdk.unsupported and the modules that require
# it. The JVM's memory options stay in executor_command:
#   executor_command=<java> -Xmx768m -XX:MaxMetaspaceSize=256m @contract-executor.args
# Executors without contract-executor-core.jar (the official build 1518) keep
#   executor_command=<java> -Xmx768m -XX:MaxMetaspaceSize=256m -jar contract-executor.jar
# packaging/setup/setup.sh and setup.ps1 make the same file in the node's folder.
set -eu

jdk=${1:?usage: executor-args.sh <jdk home> [jar dir]}
dir=${2:-}
[ -z "$dir" ] || dir="${dir%/}/"

[ -f "$jdk/release" ] || { echo "executor-args.sh: no release file in $jdk" >&2; exit 1; }
modules=$(sed -n 's/^MODULES="\(.*\)"[[:space:]]*$/\1/p' "$jdk/release" | tr ' ' '\n' \
    | grep -vx -e jdk.unsupported -e jdk.aot -e jdk.internal.vm.compiler -e jdk.internal.vm.compiler.management \
    | grep . | paste -sd, -)
case ",$modules," in
    *,java.base,*) ;;
    *) echo "executor-args.sh: no module list in $jdk/release" >&2; exit 1 ;;
esac

printf '%s\n' \
    --illegal-access=deny \
    "--limit-modules $modules" \
    "--add-modules ALL-DEFAULT" \
    "--add-reads com.credits.contract.executor=ALL-UNNAMED" \
    "-p ${dir}contract-executor-core.jar" \
    "-cp ${dir}contract-executor.jar" \
    "-m com.credits.contract.executor/com.credits.ExecutorApp"
