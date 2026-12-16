using System.Text.Json;
using BetterGenshinImpact.GameTask.AutoCombo.ComboBuild;
using BetterGenshinImpact.GameTask.AutoCombo.ComboBuild.FishRelief;

namespace BetterFI.Mac.Recognition;

/// <summary>从原版角色档案返回战术描述、元素反应和发鱼站网关信封。</summary>
internal static class CombatComboCatalog
{
    /// <summary>读取当前队伍名。网关要求的角色和反应键沿用同一份 Windows 契约。</summary>
    public static object Read(ReadOnlySpan<byte> bytes)
    {
        var party = JsonSerializer.Deserialize<List<string>>(bytes) ?? throw new ArgumentException("缺少自动连招队伍。");
        if (party.Count is < 1 or > 4)
            throw new ArgumentException("自动连招队伍需要 1 至 4 名角色。");
        var profiles = party.Select(name => AvatarProfiles.TryGet(name) is { } avatar
            ? new { Name = name, Description = string.Join("、", avatar.Tags) + "，" + AvatarProfiles.GetAdaptedDescription(avatar) }
            : new { Name = name, Description = "" }).ToDictionary(avatar => avatar.Name, avatar => avatar.Description);
        var reactions = AvatarProfiles.GetTeamTagPairs(party).Select(pair => $"{pair.Key}：{pair.Description}").ToArray();
        string? main = null;
        string? fallback = null;
        if (party.All(name => AvatarProfiles.TryGet(name) != null))
        {
            main = FishReliefEnvelope.Build(FishReliefEnvelope.TaskMain, party);
            fallback = FishReliefEnvelope.Build(FishReliefEnvelope.TaskFallback, party);
        }
        return new { Profiles = profiles, Reactions = reactions, Main = main, Fallback = fallback, Endpoint };
    }

    /// <summary>验证角色战术、反应键与发鱼站信封来自原版同一档案。</summary>
    public static void SelfTest()
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(new[] { "香菱", "行秋" });
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(Read(bytes)));
        var main = document.RootElement.GetProperty("Main").GetString() ?? "";
        if (!main.Contains("火 × 水", StringComparison.Ordinal) || !main.Contains("香菱", StringComparison.Ordinal))
            throw new InvalidOperationException("自动连招原版角色和反应信封校验失败。");
    }

    /// <summary>返回与 Windows 相同的发鱼站服务根地址。</summary>
    public static string Endpoint => FishReliefGateway.DefaultEndpoint;
}
