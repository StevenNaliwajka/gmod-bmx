include("shared.lua")

--[[--------------------------------------------------------------------------
    weapons/weapon_bmx_lock/cl_init.lua

    The lock in the hand is the lock on a locked bike: the same U-lock model, drawn by
    the same code (bmx/cl_lock.lua), where the tool gun of the SWEP's models would be.
----------------------------------------------------------------------------]]

-- Its picture in the weapon selector (cl_weapons.lua).
SWEP.DrawWeaponSelection = BMX and BMX.WeaponSelection and BMX.WeaponSelection("weapon_bmx_lock") or nil

-- In another player's hand (and your own, in third person); on the ground once dropped.
function SWEP:DrawWorldModel(flags)
    if not (BMX and BMX.DrawLockHeld) then self:DrawModel(flags) return end
    local ply = self:GetOwner()
    if IsValid(ply) then BMX.DrawLockHeld(ply, self) else BMX.DrawLockLying(self) end
end

-- FIRST PERSON. The tool gun's view model carries the arms, so it is still posed, and the
-- player's hands (their own entity, fixed to its bones) are drawn, but not the gun: the
-- lock is, in the fist. Returning true is what stops the engine drawing the gun, and with
-- it the gamemode's drawing of the hands, so they are drawn from here, through the same
-- hooks. Nothing is hidden with a material or a colour, which would have to be put back
-- for the next weapon.
function SWEP:PreDrawViewModel(vm, weapon, ply)
    if not (BMX and BMX.DrawLockHeld and IsValid(vm)) then return end
    ply = IsValid(ply) and ply or self:GetOwner()
    vm:SetupBones()
    local hands = IsValid(ply) and ply:GetHands()
    if IsValid(hands) and not hook.Run("PreDrawPlayerHands", hands, vm, ply, self) then
        hands:DrawModel()
        hook.Run("PostDrawPlayerHands", hands, vm, ply, self)
    end
    BMX.DrawLockHeld(vm, self)
    return true
end
