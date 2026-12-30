@echo off
setlocal
cd /d "%~dp0"
python -m pip install --upgrade pyinstaller pillow
python -m PyInstaller --noconfirm --onefile --windowed ^
  --name "Altare AFK" ^
  --add-data "..\core\extract_accounts.py;core" ^
  --hidden-import extract_accounts ^
  --paths ..\core ^
  altare_gui.pyw
echo.
echo 输出: %~dp0dist\Altare AFK.exe
