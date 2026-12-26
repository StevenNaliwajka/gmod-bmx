--[[--------------------------------------------------------------------------
    bmx/cl_weapons.lua

    THE WEAPON SELECTOR'S PICTURES. The base game's weapon selector (the number keys,
    the mouse wheel) draws a weapon that brings no picture of its own as a stock icon,
    so the board, the skates and the lock all looked the same there. Each now shows
    its spawn-menu picture (materials/entities/<class>.png, tools/icons/), the item
    itself.

    A SWEP takes it with one line in its client half:

        SWEP.DrawWeaponSelection = BMX.WeaponSelection("weapon_bmx_lock")

    The box with its instructions beside it is the base weapon's, as before.
----------------------------------------------------------------------------]]

BMX = BMX or {}

local pictures = {}

-- A weapon's picture as a material, read from disk once, when the weapon's file loads:
-- not on the frame the selector first opens.
function BMX.WeaponPicture(class)
    local m = pictures[class]
    if not m then
        m = Material("entities/" .. class .. ".png", "smooth")
        pictures[class] = m
    end
    return m
end

-- The selector's drawing function for `class`: the picture, square, as large as the box
-- has room for over the weapon's name (the selector writes that along the bottom).
function BMX.WeaponSelection(class)
    local m = BMX.WeaponPicture(class)
    return function(self, x, y, wide, tall, alpha)
        local size = math.floor(math.min(wide - 20, tall * 0.72))
        if size > 0 and not m:IsError() then
            surface.SetDrawColor(255, 255, 255, alpha)
            surface.SetMaterial(m)
            surface.DrawTexturedRect(math.floor(x + (wide - size) * 0.5), math.floor(y + tall * 0.05), size, size)
        end
        if self.PrintWeaponInfo then
            -- The base weapon makes its box once, from the weapon's Instructions. Those stay
            -- English in the weapon itself; it is handed the player's language for the call,
            -- and makes the box again when that has changed.
            if self.BMXInfoGen ~= BMX.Lang.Gen then self.BMXInfoGen, self.InfoMarkup = BMX.Lang.Gen, nil end
            local english = self.Instructions
            self.Instructions = BMX.L(english or "")
            self:PrintWeaponInfo(x + wide + 20, y + tall * 0.95, alpha)
            self.Instructions = english
        end
    end
end
