using System;
using System.Collections.Generic;
using System.Linq;
using BetterGenshinImpact.GameTask.AutoFight.Model;
using BetterGenshinImpact.GameTask.Common.BgiVision;
using BetterGenshinImpact.GameTask.Model.Area;
using Microsoft.Extensions.Logging;
using static BetterGenshinImpact.GameTask.Common.TaskControl;
using AutoFightSkill = BetterGenshinImpact.GameTask.AutoFight.AutoFightSkill;

namespace BetterGenshinImpact.GameTask.AutoFight.Script;

/// <summary>将 Windows 战斗画面、冷却记录和任务时钟接入共享条件求值器。</summary>
public class ConditionEvaluator
{
    /// <summary>保留供策略编辑器使用的内置函数名称。</summary>
    public static readonly HashSet<string> FunctionNames = CombatConditionProgram.FunctionNames;

    /// <summary>供 JSON 策略加载器检查动作名。</summary>
    public static bool IsValidActionName(string name, IEnumerable<string> allActionNames)
        => CombatConditionProgram.IsValidActionName(name, allActionNames);

    /// <summary>本次战斗的条件程序及动作执行记录。</summary>
    private readonly CombatConditionProgram _program;
    /// <summary>按开战时刻提供原版秒单位计时。</summary>
    private readonly DateTime _battleStartTime = DateTime.Now;
    private readonly CombatScenes _combatScenes;
    private readonly Func<ImageRegion> _captureFunc;
    private ImageRegion? _cachedCapture;
    private HashSet<int>? _qReadyCache;
    private bool? _lowHpCache;
    // 出战角色识别上下文：箭头识别需在同一 context 内累计两次相同结果才返回有效编号，
    // 跨轮复用避免每次 onfield() 求值都从零统计导致永远识别失败
    private readonly AvatarActiveCheckContext _avatarActiveCheckContext = new();


    /// <summary>创建带原版游戏识别和日志的条件求值器。</summary>
    public ConditionEvaluator(CombatScenes combatScenes, Func<ImageRegion> captureFunc, IEnumerable<string>? actionNames = null)
    {
        _combatScenes = combatScenes;
        _captureFunc = captureFunc;
        _program = new CombatConditionProgram(actionNames,
            elapsed: () => (DateTime.Now - _battleStartTime).TotalSeconds,
            lastCheck: () => (DateTime.Now - AutoFightTask.LastFightFinishCheckTime).TotalSeconds,
            burstReady: IsBurstReady,
            skillReady: name => name != null && ESkillCdTracker.IsReady(name),
            skillCooldown: name => name == null ? 0 : ESkillCdTracker.GetRemainingCd(name),
            lowHealth: EvalLowHp,
            inParty: name => _combatScenes.SelectAvatar(name) != null,
            onField: IsOnField,
            reportError: (expression, ex) => Logger.LogWarning("条件表达式求值失败：{Expr}，{Msg}", expression, ex.Message));
    }

    /// <summary>
    /// 设置缓存截图，供本次循环中的条件求值复用（q-ready, low-hp 等）。
    /// 每次循环开始时截取一次并传入，避免多次截图带来的性能开销。
    /// </summary>
    public void SetCachedCapture(ImageRegion? capture)
    {
        _cachedCapture = capture;
        _qReadyCache = null;
        _lowHpCache = null;
    }

    /// <summary>
    /// 获取截图：优先使用缓存截图，否则新建截图
    /// </summary>
    private ImageRegion GetCapture()
    {
        return _cachedCapture ?? _captureFunc();
    }


    /// <summary>按原版动作标识记录一次执行。</summary>
    public void UpdateLastExecTime(int index, string name) => _program.UpdateLastExecTime(index, name);

    /// <summary>为当前动作求值条件表达式。</summary>
    public bool Evaluate(string expression, int currentIndex, string? characterName = null, string? actionName = null)
        => _program.Evaluate(expression, currentIndex, characterName, actionName);

    /// <summary>合并前台中央图标和后台侧栏图标，每帧只检测一次。</summary>
    private bool IsBurstReady(string? targetName)
    {
        try
        {
            if (_qReadyCache == null)
            {
                var capture = GetCapture();
                var ownCapture = _cachedCapture == null;
                try
                {
                    using var clonedMat = capture.SrcMat.Clone();
                    using var clone = new ImageRegion(clonedMat, 0, 0);

                    // ① 侧边栏检测：检测所有 4 个角色侧边栏 Q 图标（主要捕获后台角色）
                    var sidePanelReady = AutoFightSkill.AvatarQSkillAsync(_combatScenes.Runtime, clone).Result;

                    // ② 场上角色中央检测：仅检测当前场上角色的中央 Q 图标
                    var centerReady = new List<int>();
                    var currentOnFieldIndex = _combatScenes.LastActiveAvatarIndex;
                    if (currentOnFieldIndex > 0)
                    {
                        // 仅对场上角色单独检测中央 Q 区域
                        centerReady = AutoFightSkill.AvatarQSkillAsync(_combatScenes.Runtime, clone,
                            new List<int> { currentOnFieldIndex }, currentOnFieldIndex).Result;
                    }

                    // ③ 合并：OR 逻辑，只要有一路检测到就视为就绪
                    _qReadyCache = new HashSet<int>(sidePanelReady.Union(centerReady));
                }
                finally
                {
                    if (ownCapture) capture.Dispose();
                }
            }

            foreach (var avatar in _combatScenes.GetAvatars())
            {
                if (targetName != null && !avatar.Name.Equals(targetName, StringComparison.OrdinalIgnoreCase))
                    continue;

                if (_qReadyCache.Contains(avatar.Index))
                {
                    return true;
                }
            }
        }
        catch (Exception e)
        {
            Logger.LogWarning("[Q检测] 异常：{Msg}", e.Message);
        }

        return false;
    }

    /// <summary>
    /// 判断当前角色是否低血量（使用缓存的截图，每轮循环只检测一次）
    /// </summary>
    private bool EvalLowHp()
    {
        if (_lowHpCache.HasValue)
            return _lowHpCache.Value;

        try
        {
            var ra = GetCapture();
            var ownRa = _cachedCapture == null;
            try
            {
                _lowHpCache = Bv.CurrentAvatarIsLowHp(ra);
                return _lowHpCache.Value;
            }
            finally
            {
                if (ownRa) ra.Dispose();
            }
        }
        catch (Exception e)
        {
            Logger.LogWarning("[低血检测] 异常：{Msg}", e.Message);
            _lowHpCache = false;
            return false;
        }
    }

    /// <summary>
    /// 判断动作的归属角色是否正在场上。
    /// 动作无归属角色（Character 为空）、归属角色不在队伍中或不在场上时返回 false。
    /// </summary>
    private bool IsOnField(string? characterName)
    {
        if (string.IsNullOrEmpty(characterName)) return false;

        // 首次求值时 LastActiveAvatarIndex 尚未初始化（InitializeTeam 只识别队伍，不识别出战角色），
        // 直接用缓存截图刷新当前出战编号；仍识别失败才返回 false，避免 onfield() 开战第一轮误判
        if (_combatScenes.LastActiveAvatarIndex <= 0)
        {
            var capture = GetCapture();
            try
            {
                // 复用跨轮识别上下文：箭头识别需同一 context 累计两次相同结果才返回有效编号，
                // 新建 context 会导致每轮都从零统计、箭头识别永远返回 -2（重试）而无法刷新 LastActiveAvatarIndex
                if (_combatScenes.GetActiveAvatarIndex(capture, _avatarActiveCheckContext) <= 0) return false;
            }
            finally
            {
                // 仅释放自己新建的截图；缓存截图归调用方管理，不在此释放
                if (_cachedCapture == null) capture.Dispose();
            }
        }

        var avatar = _combatScenes.SelectAvatar(characterName);
        return avatar != null && avatar.Index == _combatScenes.LastActiveAvatarIndex;
    }

}
