-- SPDX-License-Identifier: MPL-2.0
package body UUID_Bytes with SPARK_Mode is
   function Valid_Domain (Domain : Byte_Array) return Boolean is
   begin
      for I in Domain'Range loop
         if Domain (I) < 16#21# or else Domain (I) > 16#7E#
           or else Domain (I) = 16#3A#
         then
            return False;
         end if;
         pragma Loop_Invariant
           (for all J in Domain'First .. I =>
             Domain (J) in 16#21# .. 16#7E# and Domain (J) /= 16#3A#);
      end loop;
      return Domain'Length > 0;
   end Valid_Domain;

   procedure Set_Version_8 (Value : in out UUID) is
   begin
      Value (6) := (Value (6) and 16#0F#) or 16#80#;
   end Set_Version_8;
end UUID_Bytes;
