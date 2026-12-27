using System;
using System.IO;
using System.Diagnostics;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using Forms = System.Windows.Forms;

class Setup
{
    Window window;
    bool ru = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ru";
    string existing = Installer.Read("Compiler"), folder = Installer.Read("Location");
    bool maintenance, busy, done, removed;
    string log;
    T Get<T>(string id) where T:class { return (T)window.FindName(id); }
    Button Btn(string id) { return Get<Button>(id); }
    TextBlock Label(string id) { return Get<TextBlock>(id); }
    CheckBox Check(string id) { return Get<CheckBox>(id); }
    string T(string russian, string english) { return ru ? russian : english; }

    [STAThread]
    static void Main()
    {
        try {
            var app = new Application();
            var setup = new Setup();
#if PREVIEW
            setup.Preview();
#else
            app.Run(setup.window);
#endif
        } catch (Exception e) { MessageBox.Show(e.Message, "Mojo Setup"); }
    }

    Setup()
    {
        using (var s = Installer.Resource("Setup.xaml")) window = (Window)XamlReader.Load(s);
        using (var s = Installer.Resource("Flame.xaml")) Get<Canvas>("Flame").Children.Add((Canvas)XamlReader.Load(s));
        var art = Get<Canvas>("Art");
        for (int i = 0; i < 7; ++i) {
            double r = 95 + i * 25;
            var ring = new System.Windows.Shapes.Ellipse {
                Width = r*2, Height = r*2, Stroke = Brushes.Coral, StrokeThickness = 1,
                Opacity = .16 - i * .019 };
            Canvas.SetLeft(ring,132-r); Canvas.SetTop(ring,205-r);
            art.Children.Add(ring);
        }
        var rand = new Random(27);
        for (int i=0; i<38; i++) {
            double x=rand.Next(265), y=rand.Next(60,420);
            if (x>55 && x<210 && y>108) continue;
            var dot = new System.Windows.Shapes.Ellipse { Width=3, Height=3, Fill=Brushes.Orange, Opacity=rand.NextDouble()*.7 };
            Canvas.SetLeft(dot,x); Canvas.SetTop(dot,y); art.Children.Add(dot);
        }
        Label("Version").Text = "v" + Installer.Version;
        maintenance = existing == Installer.Version;
        if (folder == "") folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Programs\MojoWindowsDev");
        var pathBox = Get<TextBox>("Folder");
        pathBox.Text = folder.TrimEnd('\\');
        pathBox.ToolTip = pathBox.Text;
        pathBox.TextChanged += delegate { pathBox.ToolTip = pathBox.Text; };
        Check("UserPath").IsChecked = Installer.Read("UserPath") == "1";
        Check("DesktopLink").IsChecked = Installer.Read("DesktopLink") == "1";
        Check("MenuLink").IsChecked = existing == "" || Installer.Read("MenuLink") == "1" ||
            File.Exists(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs),"Mojo Windows Dev.lnk"));
        Btn("Language").Click += delegate { ru = !ru; Refresh(); };
        Btn("CloseBtn").Click += delegate { window.Close(); };
        window.Closing += delegate(object sender, System.ComponentModel.CancelEventArgs e) { e.Cancel = busy; };
        window.MouseLeftButtonDown += delegate(object sender, MouseButtonEventArgs e) {
            if (e.GetPosition(window).Y < 54 || e.GetPosition(window).X < 265) window.DragMove();
        };
        Btn("Browse").Click += delegate {
            using (var picker = new Forms.FolderBrowserDialog()) {
                picker.Description = Label("FolderLabel").Text;
                picker.SelectedPath = Get<TextBox>("Folder").Text;
                if (picker.ShowDialog() == Forms.DialogResult.OK) Get<TextBox>("Folder").Text = picker.SelectedPath;
            }
        };
        Btn("Primary").Click += delegate {
            if (done) {
                if (!removed) {
                    try {
                        Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"),
                            "/D /K .\\mojo.cmd --version") {WorkingDirectory=Installer.Read("Location"), UseShellExecute=false});
                    } catch (Exception e) { Label("Status").Text = e.Message; return; }
                }
                window.Close();
            } else Start(false);
        };
        Btn("Secondary").Click += delegate {
            if (maintenance && !done) {
                if (MessageBox.Show(window, T("Удалить Mojo из папки", "Remove Mojo from") + "\n" + folder + "?",
                    "Mojo", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes) Start(true);
            } else window.Close();
        };
        Refresh();
    }

    void Refresh()
    {
        Btn("Language").Content = ru ? "EN" : "RU";
        Btn("CloseBtn").ToolTip = T("Закрыть","Close");
        Label("Heading").Text = done ? (removed ? T("Mojo удалён","Mojo removed") : T("Mojo готов к работе","Mojo is ready"))
            : busy ? (removed ? T("Удаление Mojo","Removing Mojo") : T("Установка Mojo","Installing Mojo"))
            : maintenance ? T("Управление Mojo","Manage Mojo")
            : existing == "" ? T("Установка Mojo","Install Mojo") : T("Обновление Mojo","Update Mojo");
        Label("Detail").Text = done ? (removed ? T("Удаление завершено.","Uninstall complete.") : Installer.Read("Location"))
            : busy ? T("Windows Installer обрабатывает файлы…","Windows Installer is processing files…")
            : maintenance ? folder : (existing == "" ? T("Для текущего пользователя","For the current user")
            : existing + "   →   " + Installer.Version + T("    ·    Для текущего пользователя","    ·    Current user"));
        Label("FolderLabel").Text = T("Папка установки","Install location");
        Btn("Browse").Content = T("Обзор…","Browse…");
        Check("UserPath").Content = T("Добавить Mojo в PATH пользователя","Add Mojo to my PATH");
        Check("MenuLink").Content = T("Создать ярлык в меню «Пуск»","Create a Start menu shortcut");
        Check("DesktopLink").Content = T("Создать ярлык на рабочем столе","Create a desktop shortcut");
        Get<StackPanel>("Options").Visibility = busy || done || maintenance ? Visibility.Collapsed : Visibility.Visible;
        Get<StackPanel>("Progress").Visibility = busy || done ? Visibility.Visible : Visibility.Collapsed;
        Btn("Primary").Content = done ? (removed ? T("Готово","Done") : T("Запустить Mojo","Launch Mojo"))
            : maintenance ? T("Восстановить","Repair") : existing == "" ? T("Установить","Install") : T("Обновить","Update");
        Btn("Secondary").Content = done ? T("Закрыть","Close") : maintenance ? T("Удалить","Uninstall") : T("Отмена","Cancel");
        Btn("Primary").Visibility = Btn("Secondary").Visibility = busy ? Visibility.Hidden : Visibility.Visible;
        if (done && removed) Btn("Secondary").Visibility = Visibility.Collapsed;
        foreach (string id in new[]{"Primary","Secondary","Language","CloseBtn"}) Btn(id).IsEnabled = !busy;
        Get<StackPanel>("Page").BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(.35,1,TimeSpan.FromMilliseconds(190)));
    }

    void Update(int percent)
    {
        Label("Percent").Text = percent + "%";
        Get<Border>("Fill").BeginAnimation(FrameworkElement.WidthProperty,
            new DoubleAnimation(Get<StackPanel>("Progress").ActualWidth * percent / 100,TimeSpan.FromMilliseconds(180)));
    }

    string Flag(string id) { return Check(id).IsChecked == true ? "1" : "0"; }

    async void Start(bool remove)
    {
        if (busy) return;
        string args;
        if (maintenance) args = remove ? "REMOVE=ALL" : "REINSTALL=ALL REINSTALLMODE=vomus";
        else {
            try { folder = Installer.Validate(Get<TextBox>("Folder").Text.Trim()); }
            catch { Label("Status").Text = T("Укажите полный путь к папке, например D:\\Mojo.",@"Choose a folder such as D:\Mojo."); return; }
            args = "INSTALLFOLDER=\"" + folder + "\" ADDTOPATH=" + Flag("UserPath") +
                " STARTMENU=" + Flag("MenuLink") + " DESKTOPLINK=" + Flag("DesktopLink");
        }
        removed = remove;
        busy = true;
        Label("Status").Text = "";
        Refresh();
        Update(0);
        log = Path.Combine(Path.GetTempPath(),"MojoSetup-" + Guid.NewGuid().ToString("N").Substring(0,8) + ".log");
        try {
            var reporter = new Progress<int>(Update);
            uint code = await Task.Run(() => Installer.Run(args, log, ((IProgress<int>)reporter).Report));
            done = code == 0 || code == 3010;
            if (!done) Label("Status").Text = (code == 1618 ? T("Закрой другой установщик и повтори попытку.","Close the other installer and retry.") : "Windows Installer: " + code) + "\n" + log;
            else {
                Update(100);
                if (code == 3010) Label("Status").Text = T("Нужна перезагрузка Windows.","Restart Windows to finish.");
            }
        } catch (Exception e) { Label("Status").Text = e.Message; }
        finally { busy = false; Refresh(); }
    }
#if PREVIEW
    void Preview()
    {
        foreach (bool russian in new[]{true,false}) {
            ru=russian; Refresh();
            var page=Get<StackPanel>("Page");
            page.BeginAnimation(UIElement.OpacityProperty,null);
            var root=(FrameworkElement)window.Content;
            var size=new Size(window.Width,window.Height);
            root.Measure(size); root.Arrange(new Rect(size)); root.UpdateLayout();
            var bitmap=new RenderTargetBitmap((int)size.Width,(int)size.Height,96,96,PixelFormats.Pbgra32);
            bitmap.Render(root);
            var png=new PngBitmapEncoder(); png.Frames.Add(BitmapFrame.Create(bitmap));
            using(var f=File.Create(ru?"setup-ru.png":"setup-en.png")) png.Save(f);
        }
    }
#endif
}
