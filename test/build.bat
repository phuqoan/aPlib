cd ..\src
call makelib.bat
cd ..\test

call \msvc\setup_x86.bat
cl /nologo /O2 /MD appack.c ..\src\aplib.lib

rem x86_64-w64-mingw32-gcc -Wall -O2 -s appack.c ..\src\aplib.lib -oappack.exe

pause

