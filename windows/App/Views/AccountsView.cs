using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;
using static AgentUsage.Layout;

namespace AgentUsage;

internal enum TerminalUse
{
    /// <summary>터미널의 로그인으로 쓸 수 없는 계정</summary>
    None,
    /// <summary>터미널에서 쓰고 있는 로그인</summary>
    Current,
    /// <summary>이 계정으로 바꿀 수 있음</summary>
    Available,
    Switching,
}

/// <summary>설정의 계정 표 한 줄</summary>
/// <param name="Alias">사용자가 붙인 이름</param>
/// <param name="IsNew">방금 로그인했는지</param>
internal sealed record AccountSetting(AccountRow Row, bool IsShown, TerminalUse Terminal, string Alias, bool CanRemove, bool IsNew)
{
    internal Account Account => Row.Account;
    internal string Name => Row.Account.Name;
}

internal sealed record AccountsActions(
    Action<Account> ShowInBar, Action<Account> UseInTerminal, Action<Account, bool> Show, Action<Account, string> Rename, Action<string, int> Move,
    Action<Account> Remove, Action<AccountRow> Fix, Action<Service> SignIn, AccountLogins? Logins);

/// <summary>계정마다 어디에 쓸지를 표에서 바로 고른다.</summary>
internal sealed class AccountsView(IReadOnlyList<AccountSetting> accounts, IReadOnlyDictionary<Service, LoginLine> logins, Look look, AccountsActions actions)
{
    internal const double RingSize = 32;
    private const double ColumnWidth = 62;
    /// <summary>고리와 글 사이</summary>
    internal const double Gap = 10;
    internal const double RowHeight = 54;

    /// <summary>계정의 이름을 적는 칸을 가리키는 값</summary>
    internal static string NamePlace(Account account) => "name:" + account.Id;

    internal FrameworkElement Make() => Column(18, Services.All.Select(service => Column(6, Header(service), Group(service))));

    private Grid Header(Service service)
    {
        var title = look.Write(service.DisplayName(), TextSize.Body, weight: FontWeights.SemiBold).With(text => AutomationProperties.SetHeadingLevel(text, AutomationHeadingLevel.Level2));
        title.VerticalAlignment = VerticalAlignment.Bottom;
        var hasColumns = service == Services.All[0] && accounts.Count > 0;
        return Layout.Columns(
            0, (null, title), (ColumnWidth, hasColumns ? Heading("\uE90E", Say("작업 표시줄", "Taskbar"), Say("작업 표시줄에 숫자가 나오는 계정", "Account shown in the taskbar")) : null),
            (ColumnWidth, hasColumns ? Heading("\uE756", Say("터미널", "Terminal"), Say("터미널에서 쓰는 로그인", "Login used in the terminal")) : null),
            (ColumnWidth, hasColumns ? Heading("\uE7B3", Say("보임", "Show"), Say("팝오버와 작업 표시줄에 보일 계정", "Accounts shown in the popover and taskbar")) : null)).With(grid => grid.Padding = Edge.Row);
    }

    private StackPanel Heading(string glyph, string title, string help)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = 13, Foreground = look.Label };
        var column = Column(2, icon, look.Write(title, TextSize.Metadata, look.Label).With(text => text.HorizontalAlignment = HorizontalAlignment.Center));
        ToolTipService.SetToolTip(column, help);
        AutomationProperties.SetAccessibilityView(column, AccessibilityView.Raw);
        return column;
    }

    private Border Group(Service service)
    {
        var mine = accounts.Where(account => account.Account.Service == service).ToList();
        var login = logins.GetValueOrDefault(service);
        // 다시 로그인하는 계정이 그사이 목록에서 빠졌어도 로그인 줄은 보인다.
        var isInside = login?.Account is { } again && mine.Any(account => account.Account.Id == again.Id);
        var lines = mine.Select((account, index) => isInside && login!.Account!.Id == account.Account.Id
            ? new LoginLineView(login, account.Name, look, actions.Logins).Make()
            : (FrameworkElement)Line(account, index, mine)).ToList();
        if (login is not null && !isInside) lines.Add(new LoginLineView(login, null, look, actions.Logins).Make());
        else if (mine.Count == 0) lines.Add(Empty(service));
        // AGY는 이 PC에 로그인을 하나만 둔다.
        else if (service != Service.Antigravity) lines.Add(Add(service));
        var column = new StackPanel();
        foreach (var line in lines)
        {
            if (column.Children.Count > 0) column.Children.Add(new Border { Height = 1, Background = look.Line, Margin = new Thickness(Edge.Side + RingSize + Gap, 0, 0, 0) });
            column.Children.Add(line);
        }
        return look.CardOf(column);
    }

    private Grid Empty(Service service)
    {
        var button = ConnectionLine.Button(Say("로그인", "Sign In"), Say($"{service.DisplayName()} 로그인", $"Sign in to {service.DisplayName()}"), isProminent: true, () => actions.SignIn(service));
        return Layout.Columns(Gap, (RingSize, look.AccountRing(service, null, RingSize)), (null, look.Write(Say("로그인 안 됨", "Not signed in"), TextSize.Row)), (0, button)).With(Sized);
    }

    private Button Add(Service service) => look.Flat(
        Layout.Columns(
            Gap, (RingSize, new FontIcon { Glyph = "\uE710", FontSize = 13, Foreground = look.Number(Level.Plenty) }),
            (null, look.Write(Say($"{service.DisplayName()} 계정 추가", $"Add {service.DisplayName()} account"), TextSize.Row, look.Number(Level.Plenty)))),
        Edge.Row, new CornerRadius(0, 0, Corner.Card.BottomRight, Corner.Card.BottomLeft)).With(button =>
    {
        (button.HorizontalAlignment, button.HorizontalContentAlignment, button.Height) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, 44);
        AutomationProperties.SetName(button, Say($"{service.DisplayName()} 계정 추가", $"Add {service.DisplayName()} account"));
        button.Click += (_, _) => actions.SignIn(service);
    });

    private static void Sized(Grid line) => (line.Padding, line.MinHeight) = (Edge.Row, RowHeight);

    // 계정 한 줄

    private Grid Line(AccountSetting account, int index, IReadOnlyList<AccountSetting> group)
    {
        var row = account.Row;
        // 로그인이 풀린 계정의 옛 값을 지금 값처럼 보이지 않는다.
        var gauge = row.Fix is null ? row.FiveHour ?? row.Weekly ?? row.Gauges.FirstOrDefault() : null;
        var hasProblem = account.IsShown && row is { HasProblem: true, Status.Length: > 0 };
        var detail = hasProblem ? look.Write(row.Status, TextSize.Detail, look.Warning)
            : account.IsNew ? look.Write(Say("방금 로그인함", "Just signed in"), TextSize.Detail, look.Number(Level.Plenty)) : look.Write(row.Detail, TextSize.Detail, look.Label);
        var name = new Border { HorizontalAlignment = HorizontalAlignment.Left };
        ShowName(name, account);
        var text = Column(0, name, detail).With(column => (column.VerticalAlignment, column.Opacity) = (VerticalAlignment.Center, account.IsShown ? 1 : 0.55));
        var ring = look.AccountRing(row.Account.Service, gauge, RingSize).With(ring => ring.Opacity = account.IsShown ? 1 : 0.55);
        // 값과 다음 조회까지 남은 시간
        var help = new[] { gauge is null ? "" : $"{gauge.Title} {gauge.Percent}", hasProblem ? "" : row.Status }.Where(text => text.Length > 0).ToList();
        if (help.Count > 0) ToolTipService.SetToolTip(ring, string.Join(", ", help));
        var trash = account.CanRemove ? Trash(account) : null;
        var check = new CheckBox { IsChecked = account.IsShown, MinWidth = 0, Padding = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetName(check, Say($"{account.Name} 보이기", $"Show {account.Name}"));
        check.Click += (_, _) => actions.Show(account.Account, check.IsChecked == true);

        var cells = new List<(double?, UIElement?)> { (RingSize, ring), (Gap, null), (null, text), (30, trash) };
        if (account.IsShown && row.Fix is { } fix)
        {
            var button = ConnectionLine.Button(fix.Title, $"{account.Name} {fix.Title}", isProminent: true, () => actions.Fix(row));
            button.HorizontalAlignment = HorizontalAlignment.Center;
            cells.Add((ColumnWidth * 2, button));
        }
        else
        {
            cells.Add((ColumnWidth, Radio(Say($"{account.Name} 작업 표시줄에 보이기", $"Show {account.Name} in the taskbar"), row.IsInMenuBar, () => actions.ShowInBar(account.Account))));
            cells.Add((ColumnWidth, account.Terminal switch
            {
                TerminalUse.Current => Radio(Say($"{account.Name} 터미널에서 쓰기", $"Use {account.Name} in the terminal"), isOn: true, () => { }),
                TerminalUse.Available => Radio(Say($"{account.Name} 터미널에서 쓰기", $"Use {account.Name} in the terminal"), isOn: false, () => actions.UseInTerminal(account.Account)),
                TerminalUse.Switching => new ProgressRing { IsActive = true, Width = 18, Height = 18 }.With(busy => AutomationProperties.SetName(busy, Say($"{account.Name}으로 바꾸는 중", $"Switching to {account.Name}"))),
                _ => new Border { Background = look.Clear }.With(empty => ToolTipService.SetToolTip(empty, Say("터미널에서 쓸 수 없는 로그인입니다.", "This login can't be used in the terminal."))),
            }));
        }
        cells.Add((ColumnWidth, check));
        var line = Layout.Columns(0, cells).With(Sized);
        AutomationProperties.SetName(line, account.Name);
        line.Background = look.Clear;
        line.PointerEntered += (_, _) => Highlight(line, trash, isOver: true);
        line.PointerExited += (_, _) => Highlight(line, trash, isOver: false);
        line.ContextFlyout = More(account, index, group.Count, () => EditName(name, account));
        MakeMovable(line, account.Account.Id, index, group);
        return line;
    }

    private void Highlight(Grid line, Button? trash, bool isOver)
    {
        line.Background = isOver ? look.Hover : look.Clear;
        if (trash is not null) trash.Opacity = isOver ? 1 : 0;
    }

    /// <summary>켜져 있던 것은 다시 눌러도 그대로다. 묻고 나서 바꾸는 것은 바뀐 뒤에 화면을 다시 그린다.</summary>
    private static RadioButton Radio(string name, bool isOn, Action choose) => new RadioButton
    {
        IsChecked = isOn, MinWidth = 0, Width = 20, Padding = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Center, GroupName = Guid.NewGuid().ToString(),
    }.With(radio =>
    {
        AutomationProperties.SetName(radio, name);
        radio.Click += (_, _) =>
        {
            if (isOn) return;
            radio.IsChecked = false;
            choose();
        };
    });

    private Button Trash(AccountSetting account) => look.Flat(new FontIcon { Glyph = "\uE74D", FontSize = 14, Foreground = look.Blocked }, new Thickness(6), Corner.Chip).With(button =>
    {
        button.Opacity = 0;
        AutomationProperties.SetName(button, Say($"{account.Name} 로그인 지우기", $"Remove the login for {account.Name}"));
        ToolTipService.SetToolTip(button, Say("로그인 지우기", "Remove Login"));
        button.Click += (_, _) => actions.Remove(account.Account);
        // 키보드로 옮겨 왔을 때도 보인다.
        button.GotFocus += (_, _) => button.Opacity = 1;
        button.LostFocus += (_, _) => button.Opacity = 0;
    });

    /// <summary>끌거나 마우스를 올려야 하는 일을 키보드로도 한다.</summary>
    private MenuFlyout More(AccountSetting account, int index, int count, Action rename)
    {
        var menu = new MenuFlyout();
        void Add(string title, Action run) => menu.Items.Add(new MenuFlyoutItem { Text = title }.With(item => item.Click += (_, _) => run()));
        Add(Say("이름 바꾸기", "Rename"), rename);
        if (index > 0) Add(Say("위로 옮기기", "Move Up"), () => actions.Move(account.Account.Id, index - 1));
        if (index < count - 1) Add(Say("아래로 옮기기", "Move Down"), () => actions.Move(account.Account.Id, index + 1));
        if (account.CanRemove) Add(Say("로그인 지우기", "Remove Login"), () => actions.Remove(account.Account));
        return menu;
    }

    private void MakeMovable(Grid line, string id, int index, IReadOnlyList<AccountSetting> group)
    {
        (line.CanDrag, line.AllowDrop) = (true, true);
        line.DragStarting += (_, drag) =>
        {
            drag.Data.SetText(id);
            drag.Data.RequestedOperation = DataPackageOperation.Move;
        };
        line.DragOver += (_, drag) => drag.AcceptedOperation = DataPackageOperation.Move;
        line.Drop += async (_, drop) =>
        {
            var isBelow = drop.GetPosition(line).Y > line.ActualHeight / 2;
            if (!drop.DataView.Contains(StandardDataFormats.Text)) return;
            var moved = await drop.DataView.GetTextAsync();
            // 다른 서비스에서 끌어온 줄은 받지 않는다.
            var from = group.ToList().FindIndex(account => account.Account.Id == moved);
            if (from < 0) return;
            var place = isBelow ? index + 1 : index;
            actions.Move(moved, place > from ? place - 1 : place);
        };
    }

    // 이름

    private void ShowName(Border place, AccountSetting account)
    {
        var button = look.Flat(look.Write(account.Name, TextSize.Row, weight: FontWeights.Medium), new Thickness(5, 0, 5, 1), Corner.Chip);
        button.Margin = new Thickness(-5, 0, 0, 0);
        AutomationProperties.SetName(button, Say($"{account.Name} 이름 바꾸기", $"Rename {account.Name}"));
        ToolTipService.SetToolTip(button, Say($"{account.Name}\n눌러서 이름 바꾸기", $"{account.Name}\nClick to rename"));
        button.Click += (_, _) => EditName(place, account);
        place.Child = button;
    }

    /// <summary>비우면 메일을 이름으로 쓴다.</summary>
    private void EditName(Border place, AccountSetting account)
    {
        var box = new TextBox { Text = account.Alias, PlaceholderText = account.Account.Owner.Email ?? account.Name, Width = 220, FontSize = TextSize.Body, MinHeight = 0, Padding = new Thickness(6, 2, 6, 3), Tag = NamePlace(account.Account) };
        AutomationProperties.SetName(box, Say($"{account.Name}의 새 이름", $"New name for {account.Name}"));
        var isOver = false;
        void Finish(bool saves)
        {
            if (isOver) return;
            isOver = true;
            ShowName(place, account);
            if (saves && box.Text.Trim() != account.Alias) actions.Rename(account.Account, box.Text);
        }
        box.KeyDown += (_, key) =>
        {
            if (key.Key is not (Windows.System.VirtualKey.Enter or Windows.System.VirtualKey.Escape)) return;
            key.Handled = true;
            Finish(saves: key.Key == Windows.System.VirtualKey.Enter);
        };
        box.LostFocus += (_, _) => Finish(saves: true);
        place.Child = box;
        box.Loaded += (_, _) =>
        {
            box.Focus(FocusState.Programmatic);
            box.SelectAll();
        };
    }
}
