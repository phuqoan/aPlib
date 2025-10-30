if exist appack.exe goto test
call build.bat

pause

:test

ap_org c 1.1 1.ap
appack c 1.1 1.rp

fc /B 1.ap 1.rp

appack d 1.rp 1.out

pause

pause
