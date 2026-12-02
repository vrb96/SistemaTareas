import React, { useState } from 'react';
import { X, RotateCcw } from 'lucide-react';
import { theme } from '../theme';
import { supabase } from '../supa/supabaseClient';

// Funcionalidad extra (fuera de RF001–RF004): reactivar una clase dada de baja.
// Los alumnos inscritos la vuelven a ver con todos sus datos conservados.
export const ModalReactivarClase = ({ claseSeleccionada, setModalActual, onActualizacion }) => {
  const [cargando, setCargando] = useState(false);
  const [exito, setExito] = useState(false);
  const [error, setError] = useState('');

  const handleReactivar = async () => {
    setCargando(true);
    setError('');

    try {
      // Misma regla de RF001: no puede haber dos clases activas con la misma clave, grupo y periodo
      const { data: duplicadas, error: errorBusqueda } = await supabase
        .from('clase')
        .select('id_clase')
        .eq('uid_profesor', claseSeleccionada.uid_profesor)
        .eq('clave', claseSeleccionada.clave)
        .eq('grupo', claseSeleccionada.grupo)
        .eq('periodo_escolar', claseSeleccionada.periodo_escolar)
        .eq('estado_activacion', true)
        .neq('id_clase', claseSeleccionada.id_clase);

      if (errorBusqueda) throw errorBusqueda;
      if (duplicadas && duplicadas.length > 0) {
        throw new Error('Ya tienes una clase activa con la misma clave, grupo y periodo escolar');
      }

      const { error: updateError } = await supabase
        .from('clase')
        .update({ estado_activacion: true })
        .eq('id_clase', claseSeleccionada.id_clase);

      if (updateError) throw updateError;

      setExito(true);
      setTimeout(() => {
        if (onActualizacion) onActualizacion();
        setModalActual(null);
      }, 2000);
    } catch (err) {
      setError(err.message);
      setCargando(false);
    }
  };

  return (
    <div className="fixed inset-0 bg-black bg-opacity-50 flex justify-center items-center z-50">
      <div className={`${theme.bgContenedor} p-8 rounded-lg shadow-xl w-[500px] border border-gray-300 relative text-center`}>
        <button onClick={() => setModalActual(null)} className="absolute top-2 right-2 text-gray-700 hover:text-red-500 font-bold">
          <X size={24}/>
        </button>

        <div className="flex justify-center mb-4 text-green-700">
          <RotateCcw size={60} />
        </div>

        <h2 className={`text-[18pt] font-bold mb-2 ${theme.textContenedor} ${theme.font}`}>
          ¿Está seguro de reactivar la clase?
        </h2>
        <p className={`text-[14pt] mb-6 ${theme.textContenedor} ${theme.font}`}>
          {claseSeleccionada?.nombre} · {claseSeleccionada?.clave} · Grupo {claseSeleccionada?.grupo} · {claseSeleccionada?.periodo_escolar}
        </p>

        {error && <div className={`mb-4 p-3 rounded font-bold ${theme.bgError} ${theme.textError}`}>{error}</div>}
        {exito && <div className="mb-4 p-3 rounded font-bold bg-green-200 text-green-800">Clase reactivada con éxito</div>}

        {!exito && (
          <div className="flex justify-center gap-6 mt-6">
            <button
              onClick={handleReactivar}
              disabled={cargando}
              className="bg-green-600 text-white text-[16pt] font-bold py-2 px-10 rounded hover:bg-green-700 transition disabled:opacity-50"
            >
              {cargando ? '...' : 'Sí'}
            </button>
            <button
              onClick={() => setModalActual(null)}
              disabled={cargando}
              className={`${theme.bgPrimario} text-white text-[16pt] font-bold py-2 px-10 rounded hover:bg-blue-800 transition disabled:opacity-50`}
            >
              No
            </button>
          </div>
        )}
      </div>
    </div>
  );
};
