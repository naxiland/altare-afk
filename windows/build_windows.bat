@echo off
setlocal
cd /d "%~dp0"
python -m pip install --upgrade pyinstaller
python -m PyInstaller --noconfirm --onefile --windowed ^
  --name "Altare AFK" ^
  --add-data "..\core\extract_accounts.py;core" ^
  altare_gui.pyw
echo.
echo 输出: %~dp0dist\Altare AFK.exe
