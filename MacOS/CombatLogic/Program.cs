using System.Text.Json;
using BetterFI.Mac.Recognition;

// 仅接收条件快照和队伍名称。该进程没有图像库或模型依赖。
if (args is ["--self-test"])
{
    CombatConditionSession.SelfTest();
    CombatComboCatalog.SelfTest();
    return 0;
}
var conditions = new CombatConditionSession();
var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
using var input = new BinaryReader(Console.OpenStandardInput());
while (input.BaseStream.ReadByte() is >= 0 and var command)
{
    var length = input.ReadInt32();
    if (length is <= 0 or > 16000000) return 1;
    var bytes = input.ReadBytes(length);
    if (bytes.Length != length) return 1;
    object? result = command switch
    {
        16 => conditions.Choose(bytes),
        22 => CombatComboCatalog.Read(bytes),
        _ => throw new InvalidDataException("未知战斗策略请求")
    };
    Console.WriteLine(JsonSerializer.Serialize(result, options));
}
return 0;
