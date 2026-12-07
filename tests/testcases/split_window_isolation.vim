set laststatus=0 noruler noshowcmd
setlocal fdm=manual
setlocal fdl=99
setlocal fen
silent! normal! zE
4,5fold
3,6fold
2,7fold
1,8fold
1
normal! zo
2
normal! zo
3
normal! zo
vsplit
7
wincmd h
3
" vim: set ft=vim :
