#!/usr/bin/env bash
# Инкрементальная сборка в CI: make сравнивает mtimes, а checkout ставит каждому файлу время
# выписки — после восстановления кэша сборки всё выглядело бы изменённым. Файлы, чей blob в
# индексе тот же, что при кэшированной сборке (выписка .src-index), помечаем датой в прошлом:
# они старше любых .o, и пересобираются только настоящие изменения (dependents по .h — тоже,
# их время остаётся текущим). Смена Xcode или файлов системы сборки — пересборка объектов.
# Использование: ios/replay.sh <каталог сборки>   (в корне репозитория, на macOS)
set -euo pipefail
dir=$1
rec=$dir/.src-index
now=$(mktemp)
old=$(mktemp)
sorted=$(mktemp)
tab=$'\t'
# <sha>\t<путь> — git ls-files -s без gitlink'ов субмодулей (это каталоги, не файлы)
git ls-files -s | awk -F'\t' '{ split($1, a, " "); if (a[1] != "160000") print a[2] "\t" $2 }' > "$now"
mkdir -p "$dir"
toolchain=$(xcodebuild -version | tr '\n' ' ')
if [ -f "$rec" ] && [ -f "$dir/CMakeCache.txt" ]; then
	if [ "$(cat "$dir/.toolchain" 2> /dev/null)" != "$toolchain" ]; then
		echo "replay: сменился Xcode ($toolchain) — сборка с нуля"
		rm -rf "$dir"
		mkdir -p "$dir"
	else
		LC_ALL=C sort -t "$tab" -k 2,2 "$rec" > "$old"
		LC_ALL=C sort -t "$tab" -k 2,2 "$now" > "$sorted"
		# путь есть в обеих выписках и sha совпадает → файл не менялся
		LC_ALL=C join -t "$tab" -j 2 "$old" "$sorted" | awk -F'\t' '$2 == $3 { print $1 }' > "$old.same"
		if [ -s "$old.same" ]; then
			tr '\n' '\0' < "$old.same" | xargs -0 touch -h -t 200001010000
		fi
		# Менялись файлы системы сборки — у объектов могли измениться флаги или зависимости
		# (build.sh сюда не входит: его -D уходят в CMake, а тот сам переписывает flags.make)
		for f in port/CMakeLists.txt port/cmake/ios.cmake tools/port_stubs.py ios/deps.sh \
				port/src/net/gns.cmake port/src/audio/ffmpeg.cmake port/src/*/layer.cmake; do
			if [ "$(awk -F'\t' -v p="$f" '$2 == p' "$rec")" != "$(awk -F'\t' -v p="$f" '$2 == p' "$now")" ]; then
				echo "replay: менялся $f — объекты пересобираются"
				rm -rf "$dir"/CMakeFiles/medecomp_*.dir
				break
			fi
		done
	fi
fi
cp "$now" "$rec"
echo "$toolchain" > "$dir/.toolchain"
rm -f "$now" "$old" "$sorted" "$old.same"
echo "replay: $(wc -l < "$rec" | tr -d ' ') файлов в выписке, сборка $dir"
