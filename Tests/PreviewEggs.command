#!/bin/zsh
# Interactive launcher for the isolated QA binary. No overrides reach OldPad.app.
set -eu
cd "${0:A:h:h}"
qa=.build/OldPadQA
if [[ ! -x $qa ]] || [[ -n "$(find OldPad Tests -name '*.swift' -newer "$qa" -print -quit)" ]]; then
  print '正在构建测试版…'
  ./Tests/build-qa.sh
fi
while true; do
  print
  print '1  深夜打盹       2  小猫探头       3  月圆之夜'
  print '4  打盹和月相     5  小猫和月相     q  退出'
  print '输入编号。可在编号后加行、列，例如 5 1 6 表示第 1 行第 6 列。'
  print '预览中按 Esc 收起，回到这里可继续选择。'
  read -r 'choice?> ' row column || exit 0
  case "$choice" in
    1) args=(--nap) ;;
    2) args=(--kitten) ;;
    3) args=(--moon) ;;
    4) args=(--nap --moon) ;;
    5) args=(--kitten --moon) ;;
    q|Q|'') exit 0 ;;
    *) print '请输入 1 至 5 或 q。'; continue ;;
  esac
  if [[ -n $row ]]; then
    if [[ $choice == 3 || $row != [1-5] || ( -n $column && $column != [1-7] ) ]]; then
      print '月相无需指定图标。其他效果可选第 1 至 5 行、第 1 至 7 列。'
      continue
    fi
    args+=(-EggRow "$row")
    if [[ -n $column ]]; then args+=(-EggColumn "$column"); fi
  fi
  "$qa" --eggs "${args[@]}" -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
done
