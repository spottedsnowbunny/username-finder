@echo off
REM Builds "Username Finder.exe" into the dist folder.
cd /d "%~dp0"
echo Installing PyInstaller...
python -m pip install --upgrade pyinstaller
echo.
echo Building the app...
python -m PyInstaller --noconfirm --onefile --windowed --name "Username Finder" username_finder.py
echo.
echo Done! Your app is at: %~dp0dist\Username Finder.exe
pause
