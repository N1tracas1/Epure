using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace Epure.ViewModels;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    protected void Raise(string? name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// Toutes les propriétés calculées se relisent : plus simple que de suivre chaque dépendance.
    public void RaiseAll() => Raise(string.Empty);
}

/// Demande de confirmation affichée par-dessus la fenêtre avant toute action qui jette ou ferme quelque chose.
public sealed record Confirmation(string Title, string Message, string ConfirmText, bool Destructive, Func<Task> Action);

/// Bandeau de résultat ; `ActionText`/`Action` : bouton facultatif (vider la corbeille…).
public sealed record Notice(string Text, bool IsError = false, string? ActionText = null, Action? Action = null)
{
    public bool HasAction => Action is not null;
}
